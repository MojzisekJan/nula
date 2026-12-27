/* POSIX-backed Lua OS library. Files and processes share the result
 * convention used by the I/O library. */
#include <locale.h>
#include <sys/wait.h>

static void member(W table,const char *name,Body fn);
static void finalize(int all);

static W osFileResult(int success,const char *name) {
  if (success) return one(YES);
  int code=errno;
  W reason=text(strerror(code));
  if (name) reason=cat(text(name),cat(text(": "),reason));
  return give(3,(W[]){NIL,reason,integer(code)},0);
}
static W osExecResult(int status) {
  if (status==-1) return osFileResult(0,NULL);
  int signaled=WIFSIGNALED(status);
  int code=signaled ? WTERMSIG(status) : WIFEXITED(status) ? WEXITSTATUS(status) : status;
  return give(3,(W[]){!signaled && !code ? YES : NIL,
                      text(signaled ? "signal" : "exit"),integer(code)},0);
}
BUILTIN(os_execute) {
  if (!A(0)) return one(BOOL(system(NULL)));
  const char *command=S(needText("os.execute",1,n,a))->data;
  errno=0;
  return osExecResult(system(command));
}
BUILTIN(os_exit) {
  W v=A(0);
  int code=(!v || v==YES) ? EXIT_SUCCESS : v==NO ? EXIT_FAILURE : (int)needInteger("os.exit",1,n,a);
  if (truth(A(1))) {
    runClosers(0,NIL);
    finalize(1);
    /* Finish pipe handles without freeing an active coroutine's stack. */
    for (Obj *o=heap;o;o=o->next) if (o->type==FILEOBJ) releaseFile(V(o));
  }
  exit(code);
}
BUILTIN(os_getenv) {
  const char *v=getenv(S(needText("os.getenv",1,n,a))->data);
  return one(v ? text(v) : NIL);
}
BUILTIN(os_remove) {
  const char *name=S(needText("os.remove",1,n,a))->data;
  return osFileResult(remove(name)==0,name);
}
BUILTIN(os_rename) {
  const char *old=S(needText("os.rename",1,n,a))->data;
  const char *newName=S(needText("os.rename",2,n,a))->data;
  return osFileResult(rename(old,newName)==0,NULL);
}
BUILTIN(os_tmpname) {
  char name[]="/tmp/lua_XXXXXX";
  int fd=mkstemp(name);
  if (fd<0) failAt("unable to generate a unique filename");
  close(fd);
  return one(text(name));
}
BUILTIN(os_setlocale) {
  static const struct { const char *name; int category; } options[]={
    {"all",LC_ALL},{"collate",LC_COLLATE},{"ctype",LC_CTYPE},
    {"monetary",LC_MONETARY},{"numeric",LC_NUMERIC},{"time",LC_TIME}
  };
  const char *name=A(0) ? S(needText("os.setlocale",1,n,a))->data : NULL;
  const char *option=A(1) ? S(needText("os.setlocale",2,n,a))->data : "all";
  for (size_t i=0;i<sizeof options/sizeof options[0];i++) {
    if (!strcmp(options[i].name,option)) {
      const char *locale=setlocale(options[i].category,name);
      return one(locale ? text(locale) : NIL);
    }
  }
  char why[256];
  snprintf(why,sizeof why,"invalid option '%s'",option);
  badarg("os.setlocale",2,why);
}

BUILTIN(os_clock) { return one(real((double)clock()/CLOCKS_PER_SEC)); }
BUILTIN(os_difftime) {
  time_t later=needInteger("os.difftime",1,n,a);
  time_t earlier=needInteger("os.difftime",2,n,a);
  return one(real(difftime(later,earlier)));
}

static int dateField(W t,const char *name,int fallback,W offset) {
  W x=get(t,text(name));
  if (!x && fallback>=0) return fallback;
  W value=exactInteger(parseNumber(x));
  if (value) {
    W i=unbox(value);
    if (i>=INT_MIN+offset && i<=INT_MAX+offset) return (int)(i-offset);
  }
  const char *why=!x ? "missing in date table" : value ? "is out-of-bound" : "is not an integer";
  char message[128];
  snprintf(message,sizeof message,"field '%s' %s",name,why);
  failAt(message);
}
static void setDateFields(W t,const struct tm *tm) {
  put(t,text("year"),integer((W)tm->tm_year+1900));
  put(t,text("month"),integer((W)tm->tm_mon+1));
  put(t,text("day"),integer(tm->tm_mday));
  put(t,text("hour"),integer(tm->tm_hour));
  put(t,text("min"),integer(tm->tm_min));
  put(t,text("sec"),integer(tm->tm_sec));
  put(t,text("yday"),integer((W)tm->tm_yday+1));
  put(t,text("wday"),integer((W)tm->tm_wday+1));
  if (tm->tm_isdst>=0) put(t,text("isdst"),BOOL(tm->tm_isdst));
}
BUILTIN(os_time) {
  W t=A(0);
  time_t stamp;
  if (!t) stamp=time(NULL);
  else {
    if (!IS(t,TABLE)) expected("os.time",1,"table",n,a);
    struct tm tm={0};
    tm.tm_year=dateField(t,"year",-1,1900);
    tm.tm_mon=dateField(t,"month",-1,1);
    tm.tm_mday=dateField(t,"day",-1,0);
    tm.tm_hour=dateField(t,"hour",12,0);
    tm.tm_min=dateField(t,"min",0,0);
    tm.tm_sec=dateField(t,"sec",0,0);
    W dst=get(t,text("isdst"));
    tm.tm_isdst=dst ? truth(dst) : -1;
    stamp=mktime(&tm);
    setDateFields(t,&tm);
  }
  if (stamp==(time_t)-1) failAt("time result cannot be represented in this installation");
  return one(integer(stamp));
}

/* Validate exactly one strftime conversion at a time. This also preserves
 * embedded NUL bytes elsewhere in the Lua format string. */
static size_t dateConversion(const char *p) {
  if (*p && strchr("aAbBcCdDeFgGhHIjmMnprRStTuUVwWxXyYzZ%",*p)) return 1;
  if ((*p=='E' || *p=='O') && p[1] && strchr(*p=='E'?"cCxXyY":"deHImMSuUVwWy",p[1])) return 2;
  char why[256];
  snprintf(why,sizeof why,"invalid conversion specifier '%%%s'",p);
  badarg("os.date",1,why);
}
BUILTIN(os_date) {
  Str *fmt=S(A(0) ? needText("os.date",1,n,a) : text("%c"));
  time_t stamp=A(1) ? needInteger("os.date",2,n,a) : time(NULL);
  const char *p=fmt->data, *end=p+fmt->len;
  int utc=*p=='!';
  if (utc) p++;
  struct tm tm;
  if (!(utc ? gmtime_r(&stamp,&tm) : localtime_r(&stamp,&tm)))
    failAt("date result cannot be represented in this installation");
  if (end-p==2 && !memcmp(p,"*t",2)) {
    W t=table();
    setDateFields(t,&tm);
    return one(t);
  }
  Buffer output={0};
  while (p<end) {
    const char *start=p;
    while (p<end && *p!='%') p++;
    append(&output,start,p-start);
    if (p==end) break;
    size_t len=1+dateConversion(p+1);
    char spec[4]={0}, piece[250];
    memcpy(spec,p,len);
    append(&output,piece,strftime(piece,sizeof piece,spec,&tm));
    p+=len;
  }
  return one(built(&output));
}
static void installOS(W lib) {
  member(lib,"clock",d_os_clock);
  member(lib,"date",d_os_date);
  member(lib,"difftime",d_os_difftime);
  member(lib,"execute",d_os_execute);
  member(lib,"exit",d_os_exit);
  member(lib,"getenv",d_os_getenv);
  member(lib,"remove",d_os_remove);
  member(lib,"rename",d_os_rename);
  member(lib,"setlocale",d_os_setlocale);
  member(lib,"time",d_os_time);
  member(lib,"tmpname",d_os_tmpname);
}
