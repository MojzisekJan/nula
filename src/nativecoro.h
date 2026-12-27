/* Each active coroutine owns a native stack. No instruction stream is
 * saved. swapcontext resumes execution at the original call to yield. */
#include <ucontext.h>
typedef struct Fiber {
  Obj h;
  W body, count, *args, pc;
  int direct;
  ucontext_t code, caller;
  struct Fiber *parent;
  Trap *handler;
  int running, done, failed;
} Fiber;
static Fiber *current;
/* A resumable Leng procedure stores its locals at each yield. Its next
 * call restores that frame, then jumps to the label following the yield. */
static W pauseAt(W label,W count,W *locals) {
  Fiber *f=current;
  if (!f || !f->direct) fail("yield outside coroutine");
  if (!f->args) f->args=checked(malloc((count+1)*sizeof(W)));
  f->pc=label;
  memcpy(f->args,locals,count*sizeof(W));
  return resultAt(0);
}
static W restoreAt(W count,W *locals) {
  Fiber *f=current;
  if (!f || !f->direct) fail("expected coroutine");
  W label=f->pc;
  if (label) memcpy(locals,f->args,count*sizeof(W));
  f->pc=0;
  return label;
}
static void runDirect(Fiber *f,W n,W *a) {
  Trap handler={0};
  trap=&handler;
  if (setjmp(handler.jump)) {
    f->failed=f->done=1;
    one(thrown);
  } else {
    if (f->pc) give(n,a,0);
    F(f->body)->fn(f->body,n,a);
    f->done=!f->pc;
  }
}
static void entry(void) {
  Fiber *f=current;
  Trap handler={0};
  trap=&handler;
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
    if (wrapped) fail("cannot resume non-suspended coroutine");
    return two(NO,text("cannot resume non-suspended coroutine"));
  }
  if (!f->direct && !f->code.uc_stack.ss_sp) {
    if (getcontext(&f->code)) fail("cannot create context");
    f->code.uc_stack.ss_size=256*1024;
    f->code.uc_stack.ss_sp=checked(malloc(f->code.uc_stack.ss_size));
    f->code.uc_link=NULL;
    f->count=n;
    f->args=checked(calloc(n+1,sizeof(W)));
    if (n) memcpy(f->args,a,n*sizeof(W));
    makecontext(&f->code,entry,0);
  } else if (!f->direct) give(n,a,0);
  Trap *outer=trap;
  f->parent=current;
  current=f;
  f->running=1;
  trap=f->handler;
  if (f->direct) runDirect(f,n,a);
  else if (swapcontext(&f->caller,&f->code)) abort();
  current=f->parent;
  trap=outer;
  f->running=0;
  if (f->done) {
    free(f->args);
    free(f->code.uc_stack.ss_sp);
    f->args=NULL;
    f->code.uc_stack.ss_sp=NULL;
  }
  if (wrapped) {
    if (f->failed) raiseval(resultAt(0));
    return resultAt(0);
  }
  return give(1,(W[]){BOOL(!f->failed)},1);
}
BUILTIN(yield) {
  Fiber *f=current;
  if (!f || f->direct) fail("cannot yield from main chunk");
  give(n,a,0);
  f->handler=trap;
  if (swapcontext(&f->code,&f->caller)) abort();
  return resultAt(0);
}
BUILTIN(create) {
  if (!IS(A(0),FN)) fail("function expected");
  W x=allocobj(THREAD,sizeof(Fiber));
  PTR(Fiber,x)->body=a[0];
  PTR(Fiber,x)->direct=F(a[0])->direct;
  return one(x);
}
BUILTIN(resume) {
  if (!n) fail("thread expected");
  return resume(a[0],n-1,a+1,0);
}
BUILTIN(wrapped) { return resume(env(self,0),n,a,1); }
BUILTIN(wrap) {
  W fn=closure(d_wrapped,1);
  capture(fn,0,d_create(self,n,a));
  return one(fn);
}
