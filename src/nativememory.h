/* In the outer chunk a collection starts between statements. Expressions
 * have finished there, so its locals are the only roots on the stack.
 * Everywhere else each word of the native stacks may refer to an object. */
static TraceFrame *finalizerCaller;
static int gcStopped, gcPending, inFinalizer, generational;
static W pausePercent=200, stepPercent=100;
static Obj **gray;
static size_t grayLen, grayCapacity;
static void mark(W x) {
  if (!isptr(x) || OBJ(x)->marked) return;
  OBJ(x)->marked=1;
  if (grayLen==grayCapacity) {
    grayCapacity=grayCapacity ? grayCapacity*2 : 256;
    gray=checked(realloc(gray,grayCapacity*sizeof(Obj*)));
  }
  gray[grayLen++]=OBJ(x);
}
static uintptr_t mainStackTop;
static size_t scanned;
static int byAddress(const void *p,const void *q) {
  uintptr_t a=*(const uintptr_t *)p, b=*(const uintptr_t *)q;
  return (a>b)-(a<b);
}
/* The pages and the large objects must be in order for objectAt. */
static int ordered;
static void orderBlocks(void) {
  if (ordered) return;
  ordered=1;
  if (sortedPages!=npages) qsort(pages,npages,sizeof *pages,byAddress);
  sortedPages=npages;
  if (nlarge) qsort(large,nlarge,sizeof *large,byAddress);
  for (size_t i=0;i<nlarge;i++) largeHeader(large[i])->place=i;
}
/* The index of the last address in the list that is not above p, or -1. */
static ptrdiff_t lastBelow(void *const *list,size_t count,uintptr_t p) {
  size_t lo=0, hi=count;
  while (lo<hi) {
    size_t mid=(lo+hi)/2;
    if ((uintptr_t)list[mid]<=p) lo=mid+1; else hi=mid;
  }
  return (ptrdiff_t)lo-1;
}
/* The object that contains the address, for example a byte of a string. */
static Obj *objectAt(uintptr_t p) {
  if (npages && p>=(uintptr_t)pages[0] && p<(uintptr_t)pages[npages-1]+PAGE) {
    ptrdiff_t i=lastBelow((void *const *)pages,npages,p);
    /* Behind the end, a large object can start before the next page. */
    if (p-(uintptr_t)pages[i]<PAGE_END) {
      size_t at=(p-(uintptr_t)pages[i])/16, word=at/64;
      uint64_t bits=pages[i]->starts[word] & (UINT64_MAX>>(63-at%64));
      while (!bits) {
        if (!word) return NULL;
        bits=pages[i]->starts[--word];
      }
      Obj *o=(Obj *)((char *)pages[i]+16*(word*64+63-__builtin_clzll(bits)));
      return o->type==FREE ? NULL : o;
    }
  }
  ptrdiff_t i=lastBelow((void *const *)large,nlarge,p);
  return i>=0 && p-(uintptr_t)large[i]<large[i]->bytes ? large[i] : NULL;
}
static __attribute__((noinline)) void scanWords(const void *from,const void *to) {
  orderBlocks();
  const uintptr_t *p=(const uintptr_t *)(((uintptr_t)from+7)&~(uintptr_t)7);
  const uintptr_t *end=(const uintptr_t *)((uintptr_t)to&~(uintptr_t)7);
  if (p<end) scanned+=(end-p)*sizeof *p;
  for (;p<end;p++) {
    Obj *o=objectAt(*p);
    if (o) mark(V(o));
  }
}
static uintptr_t scanContext(const ucontext_t *context) {
  scanWords(&context->uc_mcontext.gregs,&context->uc_mcontext.gregs+1);
  return context->uc_mcontext.gregs[REG_RSP];
}
static const char *stackTop(const Fiber *f) {
  return (const char *)f->code.uc_stack.ss_sp+f->code.uc_stack.ss_size;
}
/* The running stack, and the stacks of the threads that wait for it. */
static __attribute__((noinline)) void scanStacks(void) {
  uintptr_t low=(uintptr_t)__builtin_frame_address(0);
  for (Fiber *f=current;f;f=f->parent) {
    mark(V(f));
    if (f->direct) continue;  /* it runs on the stack of its caller */
    scanWords((void *)low,stackTop(f));
    low=scanContext(&f->caller);
  }
  scanWords((void *)low,(void *)mainStackTop);
}
static int weakObject(W x) {
  return IS(x,TABLE) || IS(x,FN) || IS(x,FILEOBJ) || IS(x,THREAD);
}
static int weakMode(W t) {
  W mode=meta(t,"__mode");
  if (!IS(mode,STR)) return 0;
  return (strchr(S(mode)->data,'k') ? 1 : 0) | (strchr(S(mode)->data,'v') ? 2 : 0);
}
static int weakKeys, weakValues;
static void traceValue(W x,int weak) {
  if (!weak || !weakObject(x)) mark(x);
}
static void drainGray(void) {
  while (grayLen) {
    W x=V(gray[--grayLen]);
    switch (OBJ(x)->type) {
      case CELL: mark(B(x)->i); break;
      case FN:
        for (int i=0;i<F(x)->n;i++) mark(F(x)->env[i]);
#ifdef NULA_DYNAMIC_LOAD
        if (F(x)->fn==deferredBody || F(x)->fn==d_numberChunk) { mark(env(x,1)); mark(env(x,2)); }
#endif
        break;
      case TABLE: {
        Table *t=T(x);
        int mode=t->meta ? weakMode(x) : 0;
        weakKeys|=mode&1;
        weakValues|=mode&2;
        mark(t->meta);
        for (size_t i=0;i<t->capacity;i++) traceValue(t->array[i],mode&2);
        for (size_t i=0;i<t->size;i++) {
          W key=t->map[i].k;
          traceValue(key,mode&1);
          if (!(mode&1) || !weakObject(key) || OBJ(key)->marked)
            traceValue(t->map[i].v,mode&2);
        }
        break;
      }
      case ITER: mark(IT(x)->a); mark(IT(x)->b); mark(IT(x)->extra); break;
      case SCRATCH: {
        W *p=(W *)(OBJ(x)+1), *end=(W *)((char *)OBJ(x)+OBJ(x)->bytes);
        while (p<end) mark(*p++);
        break;
      }
      case THREAD: {
        Fiber *f=PTR(Fiber,x);
        mark(f->error); mark(f->closers);
        if (!f->done || f->failed) mark(f->body);
        if (f->done || !f->args) break;
        /* The arguments of the first call, or the locals at a direct yield,
         * where the control variables of loops are not tagged. */
        scanWords(f->args,f->args+f->saved);
        if (!f->direct && !f->running) scanWords((void *)scanContext(&f->code),stackTop(f));
        break;
      }
    }
  }
}
static void propagate(void) {
  drainGray();
  /* An ephemeron's value becomes reachable when its key does. */
  while (weakKeys) {
    for (Obj *o=heap;o;o=o->next) {
      if (!o->marked || o->type!=TABLE || weakMode(V(o))!=1) continue;
      Table *t=T(o);
      for (size_t i=0;i<t->size;i++) {
        W key=t->map[i].k;
        if (weakObject(key) && OBJ(key)->marked) mark(t->map[i].v);
      }
    }
    if (!grayLen) break;
    drainGray();
  }
}
static int dead(W x) { return weakObject(x) && !OBJ(x)->marked; }
static void clearWeak(int flags) {
  for (Obj *o=heap;o;o=o->next) {
    if (!o->marked || o->type!=TABLE) continue;
    int mode=weakMode(V(o))&flags;
    if (!mode) continue;
    Table *t=T(o);
    if (mode&2) {
      for (size_t i=0;i<t->capacity;i++) if (dead(t->array[i])) {
        t->array[i]=NIL;
      }
    }
    for (size_t i=0;i<t->size;i++) {
      Entry *e=&t->map[i];
      if ((mode&1) && dead(e->k)) {
        /* Nonzero reserved tag preserves open-addressing probe chains. */
        e->k=4;
        e->v=NIL;
      } else if ((mode&2) && dead(e->v)) {
        if (isIndex(e->k)) t->index=NIL;
        e->v=NIL;
      }
    }
  }
}
/* Keep a %p representative alive while any equal string is reachable.
 * This map contains only strings, so it needs no recursive marking. */
static void tracePointerStrings(void) {
  Table *t=T(pointerStrings);
  t->h.marked=1;
  for (Obj *o=heap;o;o=o->next) {
    if (!o->marked || o->type!=STR || S(o)->len>40) continue;
    W first=raw(pointerStrings,V(o));
    if (first) OBJ(first)->marked=1;
  }
  for (size_t i=0;i<t->size;i++) {
    Entry *e=&t->map[i];
    if (e->v && !OBJ(e->v)->marked) {
      e->k=4;  /* preserve the collision chain, as in clearWeak */
      e->v=NIL;
    }
  }
}
static void sweep(int all) {
  if (pointerStrings && !all) tracePointerStrings();
  Obj **p=&heap;
  while (*p) {
    Obj *o=*p;
    if (!all && o->marked) {
      o->marked=0;
      p=&o->next;
      continue;
    }
    *p=o->next;
    if (o->type==TABLE) {
      if (T(o)->array!=T(o)->items) free(T(o)->array);
      if (T(o)->map!=T(o)->small) free(T(o)->map);
    }
#ifdef NULA_DYNAMIC_LOAD
    if (o->type==FN && F(o)->owner) dropCompiled(V(o));
#endif
    if (o->type==THREAD) releaseStack(PTR(Fiber,o));
    if (o->type==FILEOBJ) releaseFile(V(o));
    allocated-=o->bytes;
    recycle(o);
  }
}
static int latestFirst(const void *p,const void *q) {
  uint64_t a=T(*(const W*)p)->finalizer, b=T(*(const W*)q)->finalizer;
  return (a<b)-(a>b);
}
static void finalize(int all) {
  W *pending=NULL;
  size_t count=0;
  if (nextFinalizer) {
    for (Obj *p=heap;p;p=p->next) {
      if (p->type!=TABLE || (!all && p->marked) || !T(p)->finalizer) continue;
      if (!(count%128)) pending=checked(realloc(pending,(count+128)*sizeof(W)));
      pending[count++]=V(p);
    }
  }
  if (!all) {
    for (size_t i=0;i<count;i++) mark(pending[i]);
    propagate();
    if (weakKeys || weakValues) clearWeak(3);
    sweep(0);
  }
  if (count>1) qsort(pending,count,sizeof(W),latestFirst);
  W line=sourceLine;
  const char *path=sourcePath;
  inFinalizer=1;
  finalizerCaller=traceTop;
  nonYieldable++;
  for (size_t i=0;i<count;i++) {
    W x=pending[i], fn=meta(x,"__gc");
    T(x)->finalizer=0;
    if (fn) protect(2,(W[]){fn,x},1);
  }
  nonYieldable--;
  inFinalizer=0;
  sourceLine=line;
  sourcePath=path;
  free(pending);
}
/* The locals of the first activation of the main chunk. A second one,
 * started through the debug library, does not know the other roots. */
static W *mainLocals;
static void collectWith(W count,W *locals) {
  gcPending=ordered=0;
  weakKeys=weakValues=0;
  scanned=0;
  W kind=callKind, name=callName;
  mark(library); markExtra();
  mark(nextIterator); mark(indexIterator); mark(packN);
  mark(memoryMessage); mark(methods); mark(filemethods); mark(stringMeta); mark(fileMeta);
  mark(closeStack); mark(callName);
  for (W i=0;i<nconstants;i++) mark(constants[i]);
  if (locals) for (W i=0;i<count;i++) mark(locals[i]);
  else {
    ucontext_t registers;
    getcontext(&registers);
    scanContext(&registers);
    scanStacks();
    for (W i=0;i<nr;i++) mark(results[i]);
    mark(thrown); mark(tailTarget);
  }
  propagate();
  if (weakValues) clearWeak(2);
  /* Sweep before invoking finalizers, since they may allocate and
   * resurrect objects whose graphs must survive until the next poll. */
  finalize(0);
#ifdef NULA_DYNAMIC_LOAD
  trimCompiled();
#endif
  callKind=kind;
  callName=name;
  /* Avoid tracing a large persistent graph after each short-lived
   * allocation burst. Small heaps use a lower floor for better cache locality. */
  limit=allocated*3+scanned+524288;
}
static __attribute__((noinline,cold)) W collectAnywhere(void) {
  if ((gcPending || !gcStopped) && !inFinalizer && mainStackTop) collectWith(0,NULL);
  return NIL;
}
FAST W pollHeap(void) {
  if (__builtin_expect(allocated>=limit,0)) collectAnywhere();
  return NIL;
}
static W safeCollect(W count,W *locals) {
  if (!gcPending || inFinalizer) return NIL;
  if (locals==mainLocals && !current) collectWith(count,locals);
  else collectAnywhere();
  return NIL;
}
static W collect(W count,W *locals) {
  if (allocated>=limit && !gcStopped) gcPending=1;
  return safeCollect(count,locals);
}
/* A request of the program. The next poll starts the collection. */
static void requestCollection(void) {
  gcPending=1;
  limit=0;
}
BUILTIN(collectgarbage) {
  if (inFinalizer) return one(NIL);
  const char *op=A(0)?S(needText("collectgarbage",1,n,a))->data:"collect";
  if (!strcmp(op,"count")) return one(real(allocated/1024.0));
  if (!strcmp(op,"stop")) gcStopped=1;
  else if (!strcmp(op,"restart")) gcStopped=0;
  else if (!strcmp(op,"isrunning")) return one(BOOL(!gcStopped));
  else if (!strcmp(op,"collect")) requestCollection();
  else if (!strcmp(op,"step")) {
    if (A(1)) needInteger("collectgarbage",2,n,a);
    requestCollection();
    return one(YES);
  }
  else if (!strcmp(op,"setpause") || !strcmp(op,"setstepmul")) {
    W *opt=op[3]=='p'?&pausePercent:&stepPercent;
    W old=*opt;
    *opt=A(1)?asint(a[1])/4*4:0;
    return one(integer(old));
  } else if (!strcmp(op,"generational") || !strcmp(op,"incremental")) {
    W old=text(generational?"generational":"incremental");
    generational=op[0]=='g';
    if (!generational) {
      if (A(1)) pausePercent=asint(a[1])/4*4;
      if (A(2)) stepPercent=asint(a[2])/4*4;
    }
    return one(old);
  } else {
    char why[160];
    snprintf(why,sizeof why,"invalid option '%s'",op);
    badarg("collectgarbage",1,why);
  }
  return one(integer(0));
}
#ifdef NULA_DYNAMIC_LOAD
static void closeCompiled(void);
#endif
static W finish(void) {
  finalize(1);
  sweep(1);
  free(gray);
  for (size_t i=0;i<npages;i++) free(pages[i]);
  free(pages);
  free(large);
  free(constants);
#ifdef NULA_DYNAMIC_LOAD
  closeCompiled();
#endif
  return NIL;
}
static W literal(W i) { return constants[i]; }
/* A string constant. It is the object of an equal name in the libraries, so
 * that a search for the name compares only addresses. */
static W keyText(const char *s,size_t n) {
  W x=bytes(s,n);
  Entry *e=slot(T(library),x);
  if (e) return e->k;
  for (size_t i=0;i<T(library)->size;i++) {
    W lib=T(library)->map[i].v;
    if (IS(lib,TABLE) && (e=slot(T(lib),x))) return e->k;
  }
  return x;
}
static W initLocals(W n,W *p) {
#ifdef NULA_TRACE_FRAMES
  for (W i=0;i<n;i++) p[i]=4;
#else
  memset(p,0,n*sizeof(W));
#endif
  return NIL;
}
static W initMain(W n,W *p) {
  if (!mainLocals) mainLocals=p;
  return initLocals(n,p);
}
