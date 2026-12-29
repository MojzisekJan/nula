/* Each active coroutine owns a native stack. No instruction stream is
 * saved. swapcontext resumes execution at the original call to yield. */
#include <ucontext.h>
typedef struct Fiber {
  Obj h;
  W body, count, *args, saved, pc, error, closers, depth, line;
  const char *path;
  unsigned registers;
  int locked, nesting, overflow;
  int direct;
  ucontext_t code, caller;
  struct Fiber *parent;
  Trap *handler;
  TraceFrame *trace;
  int running, done, failed;
} Fiber;
static Fiber *current;
/* Stack allocations are demand-paged. In processes with an address-space
 * limit reserve some room for many small suspended coroutines as well. */
static size_t stackBytes;
static void allocateStack(Fiber *f) {
  struct rlimit bound;
  size_t large=16*1024*1024, small=256*1024;
  if (!getrlimit(RLIMIT_AS,&bound) && stackBytes+large>bound.rlim_cur/8) large=small;
  stack_t *stack=&f->code.uc_stack;
  stack->ss_size=large;
  stack->ss_sp=malloc(large);
  if (!stack->ss_sp) {
    stack->ss_size=small;
    stack->ss_sp=checked(malloc(small));
  }
  stackBytes+=stack->ss_size;
}
static void releaseStack(Fiber *f) {
  free(f->args);
  stack_t *stack=&f->code.uc_stack;
  if (stack->ss_sp) {
    stackBytes-=stack->ss_size;
    free(stack->ss_sp);
  }
  f->args=stack->ss_sp=NULL;
  f->trace=NULL;
}
/* The statically allocated main thread is always a live weak key. */
static Fiber mainThread={.h={.type=THREAD,.marked=1},.running=1};
static W runningThread(void) { return current ? V(current) : V(&mainThread); }
BUILTIN(yield);
/* A resumable Leng procedure stores its locals at each yield. Its next
 * call restores that frame, then jumps to the label following the yield. */
static W pauseAt(W label,W count,W *locals) {
  Fiber *f=current;
  if (!f || !f->direct) fail("yield outside coroutine");
  if (!f->args) f->args=checked(malloc((count+1)*sizeof(W)));
  f->pc=label;
  f->saved=count;
#ifdef NULA_TRACE_FRAMES
  f->line=sourceLine;
  f->path=sourcePath;
#endif
  memcpy(f->args,locals,count*sizeof(W));
  return resultAt(0);
}
static W pauses(W self,W fn) {
  Fiber *f=current;
  return f && f->direct && f->body==self && IS(fn,FN) && F(fn)->fn==d_yield;
}
static W restoreAt(W count,W *locals) {
  Fiber *f=current;
  if (!f || !f->direct) return 0;
  W label=f->pc;
  if (label) memcpy(locals,f->args,count*sizeof(W));
  f->pc=0;
  return label;
}
static void runDirect(Fiber *f,W n,W *a) {
  Trap handler;
  enterTrap(&handler,NULL,NULL,1);
  if (setjmp(handler.jump)) {
    f->failed=f->done=1;
    one(thrown);
  } else {
    if (f->pc) give(n,a,0);
    enterBody(f->body,n,a,0);
    f->done=!f->pc;
  }
}
static void entry(void) {
  Fiber *f=current;
  Trap handler;
  enterTrap(&handler,NULL,NULL,1);
  if (setjmp(handler.jump)) {
    f->failed=1;
    one(thrown);
  } else invoke(f->body,f->count,f->args,0);
  f->done=1;
  if (swapcontext(&f->code,&f->caller)) abort();
  abort();
}
static W resume(W x,W n,W *a,int wrapped) {
  if (!IS(x,THREAD)) fail("thread expected");
  Fiber *f=PTR(Fiber,x);
  if (f->running || f->done) {
    const char *msg=f->done ? "cannot resume dead coroutine" : "cannot resume non-suspended coroutine";
    if (wrapped) failAt(msg);
    return two(NO,text(msg));
  }
  int parentDepth=nativeDepth+nonYieldable+1;
  /* Only the first resume also enters the coroutine body. */
  if (parentDepth>=NATIVE_LIMIT+(f->args!=NULL)) {
    if (wrapped) failAt("C stack overflow");
    return two(NO,text("C stack overflow"));
  }
  W space=f->trace ? valueSpace(f->trace) : MAXVALUES-f->count;
  if (n>space) {
    if (wrapped) failAt("too many arguments to resume");
    return two(NO,text("too many arguments to resume"));
  }
  if (!f->direct && !f->code.uc_stack.ss_sp) {
    if (getcontext(&f->code)) fail("cannot create context");
    allocateStack(f);
    f->code.uc_link=NULL;
    f->count=f->saved=n;
    f->args=checked(calloc(n+1,sizeof(W)));
    if (n) memcpy(f->args,a,n*sizeof(W));
    makecontext(&f->code,entry,0);
  } else if (!f->direct) give(n,a,0);
  Trap *outer=trap;
  int locked=nonYieldable;
  uintptr_t bottom=stackBottom;
  W closers=closeStack, depth=closeDepth, line=sourceLine;
  const char *path=sourcePath;
  closeStack=f->closers;
  closeDepth=f->depth;
  nonYieldable=f->locked;
  sourceLine=f->line;
  sourcePath=f->path;
  if (!f->direct) stackBottom=(uintptr_t)f->code.uc_stack.ss_sp+32768;
  unsigned base=registerBase;
  int nesting=nativeDepth, overflow=overflowed;
  nativeDepth=parentDepth+f->nesting;
  registerBase=f->registers;
  overflowed=f->overflow;
  f->parent=current;
#ifdef NULA_TRACE_FRAMES
  Fiber *caller=current ? current : &mainThread;
  caller->trace=traceTop;
  traceTop=f->trace;
#endif
  current=f;
  f->running=1;
  trap=f->handler;
  if (f->direct) runDirect(f,n,a);
  else if (swapcontext(&f->caller,&f->code)) abort();
  f->registers=registerBase;
  f->nesting=nativeDepth-parentDepth;
  f->overflow=overflowed;
  nativeDepth=nesting;
  registerBase=base;
  overflowed=overflow;
#ifdef NULA_TRACE_FRAMES
  f->trace=traceTop;
  traceTop=caller->trace;
  caller->trace=NULL;
#endif
  current=f->parent;
  trap=outer;
  stackBottom=bottom;
  f->locked=nonYieldable;
  f->closers=closeStack;
  f->depth=closeDepth;
  if (!f->direct || !f->pc) {
    f->path=sourcePath;
    f->line=sourceLine;
  }
  if (f->failed) {
    f->error=resultAt(0);
    if (wrapped) {
      f->error=runClosers(0,f->error);
      f->closers=f->depth=0;
    }
  }
  nonYieldable=locked;
  closeStack=closers;
  closeDepth=depth;
  sourceLine=line;
  sourcePath=path;
  f->running=0;
  if (f->done) releaseStack(f);
  if (!f->failed && nr+1>valueSpace(traceTop)) {
    if (wrapped) failAt("too many results to resume");
    return two(NO,text("too many results to resume"));
  }
  if (wrapped) {
    if (f->failed) raiseval(located(f->error));
    return resultAt(0);
  }
  return give(1,(W[]){BOOL(!f->failed)},1);
}
BUILTIN(yield) {
  Fiber *f=current;
  if (!f) fail("attempt to yield from outside a coroutine");
  if (f->direct || nonYieldable) fail("attempt to yield across a C-call boundary");
  give(n,a,0);
  f->handler=trap;
  if (swapcontext(&f->code,&f->caller)) abort();
  return resultAt(0);
}
BUILTIN(create) {
  if (!IS(A(0),FN)) expected("coroutine.create",1,"function",n,a);
  W x=allocobj(THREAD,sizeof(Fiber));
  PTR(Fiber,x)->body=a[0];
  /* A replacement of coroutine.yield can only suspend a native stack. */
  W yield=lookup(lookup(library,"coroutine"),"yield");
  PTR(Fiber,x)->direct=F(a[0])->direct && IS(yield,FN) && F(yield)->fn==d_yield;
  return one(x);
}
BUILTIN(resume) {
  if (!IS(A(0),THREAD)) expected("coroutine.resume",1,"thread",n,a);
  return resume(a[0],n-1,a+1,0);
}
BUILTIN(wrapped) { return resume(env(self,0),n,a,1); }
BUILTIN(wrap) {
  if (!IS(A(0),FN)) expected("coroutine.wrap",1,"function",n,a);
  W fn=closure(d_wrapped,1);
  capture(fn,0,d_create(self,n,a));
  return one(fn);
}
BUILTIN(running) { return two(runningThread(),BOOL(!current)); }
BUILTIN(status) {
  W x=A(0);
  if (!IS(x,THREAD)) expected("coroutine.status",1,"thread",n,a);
  Fiber *f=PTR(Fiber,x);
  return one(text(x==runningThread()?"running":f->done?"dead":f->running?"normal":"suspended"));
}
BUILTIN(isyieldable) {
  W x=n ? a[0] : runningThread();
  if (!IS(x,THREAD)) expected("coroutine.isyieldable",1,"thread",n,a);
  return one(BOOL(x!=V(&mainThread) && !(x==runningThread()?nonYieldable:PTR(Fiber,x)->locked)));
}
BUILTIN(coClose) {
  W x=A(0);
  if (!IS(x,THREAD)) expected("coroutine.close",1,"thread",n,a);
  Fiber *f=PTR(Fiber,x);
  if (f->running) failAt(x==runningThread()?"cannot close a running coroutine":"cannot close a normal coroutine");
  W closers=closeStack, depth=closeDepth;
  closeDepth=f->depth;
  closeStack=f->closers;
  /* Close handlers run in the target thread, even though its suspended
   * native frames will be discarded instead of resumed. */
  Fiber *caller=current;
  current=f;
  nonYieldable++;
  f->running=1;
  W error=runClosers(0,f->error);
  current=caller;
  nonYieldable--;
  closeDepth=depth;
  closeStack=closers;
  f->running=0;
  f->error=f->closers=f->depth=f->failed=0;
  f->done=1;
  releaseStack(f);
  return error ? two(NO,error) : one(YES);
}
static void installCoroutine(W co) {
  putraw(co,text("close"),closure(d_coClose,0));
  putraw(co,text("running"),closure(d_running,0));
  putraw(co,text("status"),closure(d_status,0));
  putraw(co,text("isyieldable"),closure(d_isyieldable,0));
}
