/* Only for specialized programs with recursive functions. The stack grows
 * up to a larger limit, and its end is a Lua error in place of a signal. */
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/resource.h>
#include <ucontext.h>
#include <unistd.h>
static const char *stackProgram,*stackChunk;
static void stackEnded(int number,siginfo_t *info,void *context) {
  intptr_t top=(intptr_t)((ucontext_t *)context)->uc_mcontext.gregs[REG_RSP];
  intptr_t distance=(intptr_t)info->si_addr-top;
  if (distance<-1048576 || distance>1048576) {
    signal(number,SIG_DFL);  /* some other fault, which happens again now */
    return;
  }
  fflush(stdout);
  dprintf(2,"%s: %s: stack overflow\n",stackProgram,stackChunk);
  _exit(1);
}
static NI32 guardStack(const NC8 *name,const NC8 *chunk) {
  static _Alignas(16) char reserve[65536];
  /* The kernel keeps at least 128 MiB of addresses free below the stack. */
  const rlim_t wanted=120*1024*1024;
  struct rlimit bound;
  if (!getrlimit(RLIMIT_STACK,&bound) && bound.rlim_cur<wanted) {
    bound.rlim_cur=bound.rlim_max<wanted ? bound.rlim_max : wanted;
    setrlimit(RLIMIT_STACK,&bound);
  }
  stackProgram=(const char *)name;
  stackChunk=(const char *)chunk;
  stack_t other={.ss_sp=reserve,.ss_size=sizeof reserve};
  struct sigaction action={.sa_sigaction=stackEnded,.sa_flags=SA_SIGINFO|SA_ONSTACK};
  if (sigaltstack(&other,NULL)) return 0;
  return sigaction(SIGSEGV,&action,NULL)==0;
}
