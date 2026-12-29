/* A GC poll runs at a safe point in the outer chunk. Expressions have
 * finished there, so their untagged C temporaries need not be scanned. */
static int suspended, gcStopped, gcPending, inFinalizer, generational;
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
      case THREAD: {
        Fiber *f=PTR(Fiber,x);
        mark(f->error); mark(f->closers);
        if (!f->done || f->failed) mark(f->body);
        if (!f->done && f->args) suspended=1;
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
  if (pointerStrings && !all && !suspended) tracePointerStrings();
  Obj **p=&heap;
  while (*p) {
    Obj *o=*p;
    if (!all && (o->marked || suspended)) {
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
static W safeCollect(W count,W *locals) {
  if (!gcPending || inFinalizer || locals!=mainLocals) return NIL;
  gcPending=0;
  suspended=weakKeys=weakValues=0;
  mark(library); markExtra();
  mark(nextIterator); mark(indexIterator); mark(packN);
  mark(methods); mark(filemethods); mark(stringMeta); mark(fileMeta);
  mark(closeStack);
  for (W i=0;i<nconstants;i++) mark(constants[i]);
  for (W i=0;i<count;i++) mark(locals[i]);
  propagate();
  if (!suspended) {
    if (weakValues) clearWeak(2);
    /* Sweep before invoking finalizers, since they may allocate and
     * resurrect objects whose graphs must survive until the next poll. */
    finalize(0);
#ifdef NULA_DYNAMIC_LOAD
    trimCompiled();
#endif
  } else sweep(0);
  /* Avoid tracing a large persistent graph after each short-lived
   * allocation burst. Small heaps use a lower floor for better cache locality. */
  limit=allocated*3+524288;
  return NIL;
}
static W collect(W count,W *locals) {
  if (allocated>=limit && !gcStopped) gcPending=1;
  return safeCollect(count,locals);
}
BUILTIN(collectgarbage) {
  if (inFinalizer) return one(NIL);
  const char *op=A(0)?S(needText("collectgarbage",1,n,a))->data:"collect";
  if (!strcmp(op,"count")) return one(real(allocated/1024.0));
  if (!strcmp(op,"stop")) gcStopped=1;
  else if (!strcmp(op,"restart")) gcStopped=0;
  else if (!strcmp(op,"isrunning")) return one(BOOL(!gcStopped));
  else if (!strcmp(op,"collect")) gcPending=1;
  else if (!strcmp(op,"step")) {
    if (A(1)) needInteger("collectgarbage",2,n,a);
    gcPending=1;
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
  while (pages) {
    Page *prev=pages->prev;
    free(pages);
    pages=prev;
  }
  free(constants);
#ifdef NULA_DYNAMIC_LOAD
  closeCompiled();
#endif
  return NIL;
}
static W literal(W i) { return constants[i]; }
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
