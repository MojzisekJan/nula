/* Native closures keep captured Lua locals in shared cells. Debugging
 * inspects these objects and the generated function metadata directly. */
static W registry, nativeIds, threadHooks, failedThreads;
static void markDebug(void) {
  mark(failedThreads); mark(registry); mark(nativeIds); mark(threadHooks); mark(fileMetaOverrides);
  mark(numberMeta); mark(booleanMeta); mark(nilMeta);
  mark(functionMeta); mark(threadMeta); mark(lightMeta);
  for (TraceFrame *fr=traceTop;fr;fr=fr->previous) {
    mark(fr->fn);
    mark(fr->unwound);
    mark(fr->name);
  }
}
static W weakKeyMap(void) {
  W map=table(), mt=table();
  putraw(mt,text("__mode"),text("k"));
  T(map)->meta=mt;
  return map;
}
BUILTIN(dbg_registry) {
  if (!registry) {
    registry=table();
    putraw(registry,integer(1),V(&mainThread));
    putraw(registry,integer(2),library);
    putraw(registry,text("_LOADED"),loaded);
    putraw(registry,text("_PRELOAD"),preload);
    putraw(registry,text("_CLIBS"),table());
    putraw(registry,text("FILE*"),fileMeta);
  }
  if (threadHooks) putraw(registry,text("_HOOKKEY"),threadHooks);
  putraw(registry,text("_IO_input"),defaultIn);
  putraw(registry,text("_IO_output"),defaultOut);
  return one(registry);
}
BUILTIN(dbg_getmetatable) {
  if (!n) badarg("debug.getmetatable",1,"value expected");
  return one(valueMeta(a[0]));
}
BUILTIN(dbg_setmetatable) {
  W x=A(0), mt=A(1);
  if (n<2 || (mt && !IS(mt,TABLE))) expected("debug.setmetatable",2,"nil or table",n,a);
  switch (tag(x)) {
    case TABLE:
      T(x)->meta=mt;
      if (!T(x)->finalizer && lookup(mt,"__gc")) T(x)->finalizer=++nextFinalizer;
      break;
    case INT: case FLOAT: numberMeta=mt; break;
    case STR: stringMeta=mt; break;
    case FN: functionMeta=mt; break;
    case THREAD: threadMeta=mt; break;
    case CELL: lightMeta=mt; break;
    case FILEOBJ:
      if (!fileMetaOverrides) fileMetaOverrides=weakKeyMap();
      putraw(fileMetaOverrides,x,mt ? mt : NO);
      break;
    default: if (!x) nilMeta=mt; else booleanMeta=mt;
  }
  return one(x);
}
/* File handles are the only full userdata and have no uservalue slots. */
BUILTIN(dbg_getuservalue) {
  if (A(1)) needInteger("debug.getuservalue",2,n,a);
  return one(NIL);
}
BUILTIN(dbg_setuservalue) {
  if (A(2)) needInteger("debug.setuservalue",3,n,a);
  if (IS(A(0),CELL)) badarg("debug.setuservalue",1,"userdata expected, got light userdata");
  if (!IS(A(0),FILEOBJ)) expected("debug.setuservalue",1,"userdata",n,a);
  if (n<2) badarg("debug.setuservalue",2,"value expected");
  return one(NIL);
}
BUILTIN(dbg_setcstacklimit) {
  /* Compatibility function in Lua 5.4. The C call depth is fixed. */
  needInteger("debug.setcstacklimit",1,n,a);
  return one(integer(200));
}

static int upIndex(const char *name,int pos,W n,W *a,int required) {
  W index=needInteger(name,pos+1,n,a);
  W fn=A(pos-1);
  if (!IS(fn,FN)) expected(name,pos,"function",n,a);
#ifdef NULA_DYNAMIC_LOAD
  materialize(fn);
#endif
  if (index>0 && index<=F(fn)->n) return (int)index-1;
  if (required) badarg(name,pos+1,"invalid upvalue index");
  return -1;
}
BUILTIN(dbg_getupvalue) {
  int i=upIndex("debug.getupvalue",1,n,a,0);
  if (i<0) return none();
  W fn=a[0], value=env(fn,i);
  const char *name=upvalueName(F(fn)->fn,i);
  if (name) return two(text(name),getcell(value));
  /* A match iterator keeps an internal state object, never a public value. */
  return two(text(""),IS(value,ITER) ? NIL : value);
}
BUILTIN(dbg_setupvalue) {
  if (n<3) badarg("debug.setupvalue",3,"value expected");
  int i=upIndex("debug.setupvalue",1,n,a,0);
  if (i<0) return none();
  const char *name=upvalueName(F(a[0])->fn,i);
  if (!name) return none();  /* native helpers depend on typed captures */
  setcell(env(a[0],i),a[2]);
  return one(text(name));
}
BUILTIN(dbg_upvalueid) {
  int i=upIndex("debug.upvalueid",1,n,a,0);
  if (i<0) return one(NIL);
  W fn=a[0];
  if (upvalueName(F(fn)->fn,i)) return one(env(fn,i));
  /* Native slots have distinct identities even when their values match. */
  if (!nativeIds) nativeIds=weakKeyMap();
  W ids=raw(nativeIds,fn);
  if (!ids) putraw(nativeIds,fn,ids=table());
  W k=integer(i+1), id=raw(ids,k);
  if (!id) putraw(ids,k,id=cell(NIL));
  return one(id);
}
BUILTIN(dbg_upvaluejoin) {
  int dst=upIndex("debug.upvaluejoin",1,n,a,1);
  int src=upIndex("debug.upvaluejoin",3,n,a,1);
  if (!upvalueName(F(a[0])->fn,dst)) badarg("debug.upvaluejoin",1,"Lua function expected");
  if (!upvalueName(F(a[2])->fn,src)) badarg("debug.upvaluejoin",3,"Lua function expected");
  capture(a[0],dst,env(a[2],src));
  return none();
}

/* Hook state belongs to the thread. The private weak-key map lets an
 * otherwise unreferenced coroutine and its callback be collected. */
typedef struct {
  W thread, fn, line, kind, name, count, *values;
  int tail;
  W first;
} HookEvent;
static HookEvent *activeEvent;
static W debugThread(W n,W *a,int *skip) {
  *skip=IS(A(0),THREAD);
  return *skip ? a[0] : runningThread();
}
static Iter *hookFor(W thread) {
  W state=threadHooks ? raw(threadHooks,thread) : NIL;
  return state ? IT(state) : NULL;
}
BUILTIN(dbg_sethook) {
  int skip;
  W thread=debugThread(n,a,&skip), fn=A(skip);
  char mask[4]={0};
  int len=0, count=0;
  if (fn) {
    const char *events=S(needText("debug.sethook",skip+2,n,a))->data;
    if (!IS(fn,FN)) expected("debug.sethook",skip+1,"function",n,a);
    count=A(skip+2) ? (int)needInteger("debug.sethook",skip+3,n,a) : 0;
    for (const char *p="crl";*p;p++) if (strchr(events,*p)) mask[len++]=*p;
  }
  if (hookFor(thread)) {
    putraw(threadHooks,thread,NIL);
    hooksActive--;
  }
  if (len || count>0) {
    if (!threadHooks) threadHooks=weakKeyMap();
    W state=allocobj(ITER,sizeof(Iter));
    Iter *it=IT(state);
    it->a=fn;
    it->b=text(mask);
    it->extra=integer(count);
    it->pos=count;
    putraw(threadHooks,thread,state);
    hooksActive++;
  }
  return none();
}
BUILTIN(dbg_gethook) {
  int skip;
  Iter *it=hookFor(debugThread(n,a,&skip));
  if (!it) return one(NIL);
  return give(3,(W[]){it->a,it->b,it->extra},0);
}
static void runHook(W callback,const char *event,W line,HookEvent *frame) {
  W count=nr;
  W local[count<128 ? count+1 : 1];
  W *copy=count<128 ? local : (W *)(OBJ(allocobj(SCRATCH,sizeof(Obj)+count*sizeof(W)))+1);
  if (count) memcpy(copy,results,count*sizeof(W));
  if (frame->values==results) frame->values=copy;
  HookEvent *outer=activeEvent;
  const char *path=sourcePath;
  W savedLine=sourceLine, target=tailTarget, kind=callKind, name=callName;
  int lock=nonYieldable;
  Trap guard;
  enterTrap(&guard,trap,traceTop,0);
  activeEvent=frame;
  nonYieldable++;
  int failed;
  if (setjmp(guard.jump)) failed=1;
  else {
    if (nativeDepth+nonYieldable>=NATIVE_LIMIT) fail("C stack overflow");
    invokeNamed(callback,2,(W[]){text(event),line},0,9,text("?"));
    failed=0;
  }
  trap=guard.outer;
  nonYieldable=lock;
  activeEvent=outer;
  sourcePath=path;
  sourceLine=savedLine;
  callKind=kind;
  callName=name;
  tailTarget=target;
  if (failed) raiseval(thrown);
  give(count,copy,0);
}
static void debugCall(W fn,W count,W *args,int returning) {
  W thread=runningThread();
  /* A direct coroutine continues the same activation after a suspension. */
  if (current && current->direct && current->body==fn && current->pc) return;
  if (activeEvent && activeEvent->thread==thread) return;
  Iter *it=hookFor(thread);
  if (!it) return;
  const FunctionInfo *body=bodyInfo(F(fn)->fn);
  /* A fresh Lua activation starts a new line event even if the caller
   * used the same line in the same file (e.g. tail recursion). */
  if (body && returning!=1) sourcePath=NULL;
  if (!strchr(S(it->b)->data,returning==1?'r':'c')) return;
  W line=-1;
  if (body) line=returning==1 ? sourceLine :
    body->lines && body->lines[0] ? body->lines[0] : body->line;
  int tail=returning==2 || (returning==1 && traceTop && traceTop->tail);
  HookEvent frame={thread,fn,line,traceTop?traceTop->kind:callKind,
                   traceTop?traceTop->name:callName,count,args,tail,1};
  if (returning==1 && traceTop) frame.first+=body ? body->params : traceTop->count;
  runHook(it->a,returning==1?"return":returning==2?"tail call":"call",NIL,&frame);
}
static void debugLine(void) {
  W thread=runningThread();
  if (activeEvent && activeEvent->thread==thread) return;
  Iter *it=hookFor(thread);
  if (!it) return;
  HookEvent frame={thread,traceTop ? traceTop->fn : current ? current->body : mainFn,
                   sourceLine,traceTop?traceTop->kind:0,traceTop?traceTop->name:NIL,0,NULL,0};
  if (strchr(S(it->b)->data,'l')) runHook(it->a,"line",sourceLine<0?NIL:integer(sourceLine),&frame);
}
/* Count Lua operations independently of line changes. A Lua hook itself
 * advances the instruction counter without recursively delivering hooks. */
static W hookSteps(W steps) {
  if (__builtin_expect(!hooksActive,1)) return NIL;
  W thread=runningThread();
  Iter *it=hookFor(thread);
  while (it && it->pos>0 && steps>=it->pos) {
    steps-=it->pos;
    it->pos=unbox(it->extra);
    if (!activeEvent || activeEvent->thread!=thread) {
      HookEvent frame={thread,traceTop?traceTop->fn:mainFn,sourceLine,
                       traceTop?traceTop->kind:0,traceTop?traceTop->name:NIL,0,NULL,0};
      runHook(it->a,"count",NIL,&frame);
      it=hookFor(thread);
    }
  }
  if (it && it->pos>0) it->pos-=steps;
  return NIL;
}

/* Nobody else needs these lines, a call or an error reports its own. */
FAST W atLine(W id,W line) {
  if (__builtin_expect(hooksActive,0)) here(id,line);
  return NIL;
}
static __attribute__((noinline,cold)) void hookedStep(W id,W line) {
  if (line) here(id,line);
  hookSteps(1);
}
FAST W step(W id,W line) {
  if (__builtin_expect(hooksActive,0)) hookedStep(id,line);
  return NIL;
}
static TraceFrame *debugFrame(W thread,W level) {
  if (level<0) return NULL;
  TraceFrame *f=thread==runningThread()?traceTop:PTR(Fiber,thread)->trace;
  while (f && level-->0) f=f->previous;
  return f;
}
static void nameFinalizer(TraceFrame *f) {
  if (!inFinalizer || f->kind || f->previous!=finalizerCaller) return;
  f->kind=7;
  f->name=text("__gc");
}
static const char *debugNameKind(W kind) {
  static const char *names[]={"","method","local","upvalue","field","global","for iterator","metamethod","constant","hook"};
  return kind>0 && kind<=9 ? names[kind] : "";
}
BUILTIN(dbg_getinfo) {
  int skip;
  W thread=debugThread(n,a,&skip), fn=A(skip), line=-1;
  const char *what=A(skip+1) ? S(needText("debug.getinfo",skip+2,n,a))->data : "flnSrtu";
  if (*what=='>') badarg("debug.getinfo",skip+2,"invalid option '>'");
#ifdef NULA_DYNAMIC_LOAD
  materialize(fn);
#endif
  HookEvent *event=NULL;
  TraceFrame *frame=NULL;
  if (!IS(fn,FN)) {
    W level=needInteger("debug.getinfo",skip+1,n,a);
    Fiber *f=PTR(Fiber,thread);
    frame=debugFrame(thread,level);
    if (level==2 && activeEvent && activeEvent->thread==thread) {
      event=activeEvent;
      fn=event->fn;
      line=event->line;
    } else if (frame) {
      fn=frame->fn;
      if (bodyInfo(F(fn)->fn)) line=frame->line;
    } else if (level==0 && thread==runningThread()) fn=self;
    else if (level==1 && thread==runningThread()) {
      fn=current ? current->body : mainFn;
      line=sourceLine;
    } else if (level==1 && ((f->args && !f->done) || f->failed)) {
      fn=f->body;
      line=f->line;
    } else return one(NIL);
  }
  if (what[strspn(what,"flnSrtuL")]) badarg("debug.getinfo",skip+2,"invalid option");
  W info=table();
  if (!debugFunction(F(fn)->fn,info,what)) {
    if (strchr(what,'S')) {
      putraw(info,text("source"),text("=[C]"));
      putraw(info,text("short_src"),text("[C]"));
      putraw(info,text("what"),text("C"));
      putraw(info,text("linedefined"),integer(-1));
      putraw(info,text("lastlinedefined"),integer(-1));
    }
    if (strchr(what,'u')) {
      putraw(info,text("nparams"),integer(0));
      putraw(info,text("isvararg"),YES);
    }
  }
  if (strchr(what,'u')) putraw(info,text("nups"),integer(F(fn)->n));
  if (strchr(what,'f')) putraw(info,text("func"),fn);
  if (strchr(what,'l')) putraw(info,text("currentline"),integer(line));
  if (frame) nameFinalizer(frame);
  int tail=event ? event->tail : frame && frame->tail;
  if (strchr(what,'t')) putraw(info,text("istailcall"),BOOL(tail));
  if (strchr(what,'r')) {
    putraw(info,text("ftransfer"),integer(event && event->count ? event->first : 0));
    putraw(info,text("ntransfer"),integer(event ? event->count : 0));
  }
  if (strchr(what,'n')) {
    W kind=tail ? 0 : event ? event->kind : frame ? frame->kind : 0;
    putraw(info,text("namewhat"),text(debugNameKind(kind)));
    if (kind) putraw(info,text("name"),event?event->name:frame->name);
  }
  return one(info);
}
static W localAccess(W n,W *a,int write) {
  int skip;
  W thread=debugThread(n,a,&skip);
  const char *op=write ? "debug.setlocal" : "debug.getlocal";
  W i=needInteger(op,skip+2,n,a);
  if (!write && IS(A(skip),FN)) {
#ifdef NULA_DYNAMIC_LOAD
    materialize(a[skip]);
#endif
    Body fn=F(a[skip])->fn;
    const FunctionInfo *body=bodyInfo(fn);
    const char *param=body && i>0 && i<=body->params ? localName(fn,i-1,0) : NULL;
    return one(param ? text(param) : NIL);
  }
  W level=needInteger(op,skip+1,n,a);
  W *value=NULL;
  const char *name=NULL;
  if (write && n<skip+3) badarg(op,skip+3,"value expected");
  if (level==2 && activeEvent && activeEvent->first && thread==activeEvent->thread) {
    i-=activeEvent->first-1;
    if (i<1 || i>activeEvent->count) return one(NIL);
    name="(C temporary)";
    value=&activeEvent->values[i-1];
  } else {
    TraceFrame *f=debugFrame(thread,level);
    if (!f) badarg(op,skip+1,"level out of range");
    Body fn=F(f->fn)->fn;
    const FunctionInfo *body=bodyInfo(fn);
    if (!body && i>0 && i<=f->count) {
      name="(C temporary)";
      value=&f->args[i-1];
    } else if (body && body->vararg && i<0 && i>=body->params-f->count) {
      name="(vararg)";
      value=&f->args[body->params-i-1];
    } else if (body && f->locals && i>0) {
      /* Slot numbers are dense across all blocks. Lua indexes only the
       * names in scope at this point, before a local's initializer. */
      for (W j=0;j<f->nlocals && j<body->slots;j++) {
        const char *candidate=localName(fn,j,f->line);
        /* Tag 4 marks an unbound slot, including locals on the same
         * source line whose scope has already ended. */
        if (!candidate || f->locals[j]==4) continue;
        if (--i) continue;
        name=candidate;
        W *slot=f->locals+j;
        if (localCaptured(fn,j)) {
          if (!IS(*slot,CELL)) return one(NIL);
          value=&B(*slot)->i;
        } else if (!IS(*slot,ITER) && !IS(*slot,SCRATCH)) value=slot;
        break;
      }
    }
  }
  if (!value) return one(NIL);
  if (!write) return two(text(name),*value);
  *value=a[skip+2];
  return one(text(name));
}
BUILTIN(dbg_getlocal) { return localAccess(n,a,0); }
BUILTIN(dbg_setlocal) { return localAccess(n,a,1); }
/* Resolve functions visible through package.loaded before falling back to
 * the call-site name. Only inspect raw string keys, never invoke user code. */
static W publishedFunction(W fn) {
  if (!IS(loaded,TABLE)) return NIL;
  Table *modules=T(loaded);
  for (size_t i=0;i<modules->size;i++) {
    Entry e=modules->map[i];
    if (!IS(e.k,STR)) continue;
    if (e.v==fn) return e.k;
    if (!IS(e.v,TABLE)) continue;
    Table *members=T(e.v);
    for (size_t j=0;j<members->size;j++) {
      Entry field=members->map[j];
      if (field.v==fn && IS(field.k,STR))
        return e.v==library ? field.k : cat(e.k,cat(text("."),field.k));
    }
  }
  return NIL;
}
static W frameDescription(TraceFrame *fr) {
  nameFinalizer(fr);
  const FunctionInfo *body=bodyInfo(F(fr->fn)->fn);
  W path=body ? text(chunkName(body->unit)) : text("[C]");
  if (S(path)->len>59) path=cat(text("..."),bytes(S(path)->data+S(path)->len-56,56));
  W description;
  W published=publishedFunction(fr->fn);
  if (published) description=cat(text("function '"),cat(published,text("'")));
  else if (!fr->tail && fr->kind && IS(fr->name,STR)) {
    W prefix=cat(text(debugNameKind(fr->kind)),text(" '"));
    description=cat(prefix,cat(fr->name,text("'")));
  } else if (!body) description=text("?");
  else if (!body->line) description=text("main chunk");
  else {
    W location=cat(path,cat(text(":"),integer(body->line)));
    description=cat(text("function <"),cat(location,text(">")));
  }
  if (body && fr->line>0) path=cat(path,cat(text(":"),integer(fr->line)));
  W result=cat(path,cat(text(": in "),description));
  return fr->tail ? cat(result,text("\n\t(...tail calls...)")) : result;
}
static void appendFrame(W t,W frame) {
  size_t next=T(t)->length+1;
  putraw(t,integer(next),frame);
  /* Rehashing may increase the length hint to the new array capacity. */
  T(t)->length=next;
}
static void saveFailureTrace(Trap *target) {
  W frames=table();
  if (traceTop) traceTop->line=sourceLine;
  for (TraceFrame *f=traceTop;f && f!=target->trace;f=f->previous)
    appendFrame(frames,frameDescription(f));
  if (target->trace) target->trace->unwound=frames;
  else if (current) {
    if (!failedThreads) failedThreads=weakKeyMap();
    putraw(failedThreads,runningThread(),frames);
  }
}
static int luaTarget(W fn) {
#ifdef NULA_DYNAMIC_LOAD
  if (IS(fn,FN) && (F(fn)->fn==deferredBody || F(fn)->fn==d_numberChunk)) return 1;
#endif
  return IS(fn,FN) && bodyInfo(F(fn)->fn)!=NULL;
}
/* Count frames first. Deep recursion can produce more than one hundred
 * thousand frames, but only the first ten and last eleven are printed. */
typedef struct { Buffer output; W start, at, end; } TraceWriter;
static void traceLine(TraceWriter *w,TraceFrame *fr,W saved) {
  W i=w->at++;
  if (w->start<0 || i<w->start) return;
  if (w->end-w->start>22 && i-w->start>=10 && w->end-i>11) {
    if (i-w->start==10) {
      appendStr(&w->output,text("\n\t...\t(skipping "));
      appendStr(&w->output,integer(w->end-i-12));
      appendStr(&w->output,text(" levels)"));
    }
    return;
  }
  append(&w->output,"\n\t",2);
  appendStr(&w->output,fr ? frameDescription(fr) : saved);
}
static void traceSaved(TraceWriter *w,W saved) {
  if (saved) for (size_t i=0;i<T(saved)->length;i++) traceLine(w,NULL,T(saved)->array[i]);
}
BUILTIN(dbg_traceback) {
  int skip;
  W thread=debugThread(n,a,&skip), msg=A(skip);
  if (msg && !IS(msg,STR) && !numericTag(msg)) return one(msg);
  TraceWriter w={.start=A(skip+1) ? needInteger("debug.traceback",skip+2,n,a) : thread==runningThread()};
  if (msg) {
    appendStr(&w.output,msg);
    append(&w.output,"\n",1);
  }
  appendStr(&w.output,text("stack traceback:"));
  Fiber *fiber=PTR(Fiber,thread);
  if (fiber->failed && failedThreads) {
    W failed=raw(failedThreads,thread);
    if (failed) w.end=T(failed)->length;
    traceSaved(&w,failed);
  } else {
    TraceFrame *top=debugFrame(thread,0);
    w.end=fiber==&mainThread;
    for (TraceFrame *fr=top;fr;fr=fr->previous)
      w.end+=1+(fr->unwound ? T(fr->unwound)->length : 0);
    for (TraceFrame *fr=top;fr;fr=fr->previous) {
      traceSaved(&w,fr->unwound);
      traceLine(&w,fr,NIL);
    }
    if (fiber==&mainThread) traceLine(&w,NULL,text("[C]: in ?"));
  }
  return one(built(&w.output));
}

/* Lua's command-line error handler is also active while a top-level
 * reader supplies source text. pcall keeps the original error value. */
static W messageWithTrace(W value) {
  W message;
  if (IS(value,STR) || numericTag(value)) message=strval(value);
  else {
    W method=meta(value,"__tostring");
    if (method) {
      W result=invoke(method,1,&value,0);
      if (IS(result,STR)) return result;
    }
    message=cat(text("(error object is a "),cat(text(typenameof(value)),text(" value)")));
  }
  if (!traceTop) return message;
  traceTop->line=sourceLine;
  /* The Lua command line passes the message as a zero-terminated string. */
  if (memchr(S(message)->data,0,S(message)->len)) message=text(S(message)->data);
  return d_dbg_traceback(0,2,(W[]){message,integer(0)});
}
static _Noreturn void uncaught(W value) {
  static int handling;
  W message=NIL;
  if (!handling++) {
    message=isMemoryMessage(value) ? value : messageWithTrace(value);
    traceTop=NULL;
    message=runClosers(0,message);
  }
  if (programName && *programName) fprintf(stderr,"%s: ",programName);
  fprintf(stderr,"%s\n",IS(message,STR)?S(message)->data:"error in error handling");
  exit(1);
}

static void installDebug(W lib) {
  member(lib,"traceback",d_dbg_traceback);
  member(lib,"getregistry",d_dbg_registry);
  member(lib,"getmetatable",d_dbg_getmetatable);
  member(lib,"setmetatable",d_dbg_setmetatable);
  member(lib,"getuservalue",d_dbg_getuservalue);
  member(lib,"setuservalue",d_dbg_setuservalue);
  member(lib,"setcstacklimit",d_dbg_setcstacklimit);
  member(lib,"getupvalue",d_dbg_getupvalue);
  member(lib,"setupvalue",d_dbg_setupvalue);
  member(lib,"upvalueid",d_dbg_upvalueid);
  member(lib,"upvaluejoin",d_dbg_upvaluejoin);
  member(lib,"gethook",d_dbg_gethook);
  member(lib,"sethook",d_dbg_sethook);
  member(lib,"getinfo",d_dbg_getinfo);
  member(lib,"getlocal",d_dbg_getlocal);
  member(lib,"setlocal",d_dbg_setlocal);
}
