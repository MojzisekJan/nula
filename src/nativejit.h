/* Only included for --dynamic-load. Each generated closure keeps its
 * defining unit mapped, including nested closures returned to the host. */
#include <dlfcn.h>
#include <sys/wait.h>

static const NativeOps hostOps;
typedef struct CompiledUnit {
  struct CompiledUnit *next;
  W source,name,display,id;
  size_t refs;
  int stripped;
  void *handle;
  const NativeCode *code;
} CompiledUnit;
static CompiledUnit *compiledUnits;
static unsigned consecutiveLoads, sinceCollect;

static W ownedClosure(CompiledUnit *p,Body body,int n) {
  W fn=closure(body,n);
  F(fn)->owner=p;
  p->refs++;
  return fn;
}
static W pluginClosure(W id,Body body,int n) {
  for (CompiledUnit *p=compiledUnits;p;p=p->next)
    if (p->id==id) return ownedClosure(p,body,n);
  fail("unmapped native unit");
}
static void dropCompiled(W fn) { F(fn)->owner->refs--; }
static void trimCompiled(void) {
  /* After a sweep, retain at most 16 unreferenced units. */
  unsigned idle=0;
  CompiledUnit **link=&compiledUnits;
  while (*link) {
    CompiledUnit *p=*link;
    if (p->refs || ++idle<=16) link=&p->next;
    else {
      *link=p->next;
      dlclose(p->handle);
      free(p);
    }
  }
}

static const FunctionInfo *compiledInfo(Body fn) {
  for (CompiledUnit *p=compiledUnits;p;p=p->next) {
    for (size_t i=0;i<p->code->count;i++)
      if (p->code->functions[i]==fn) return p->code->info+i;
  }
  return NULL;
}
static W compiledSource(W id) {
  for (CompiledUnit *p=compiledUnits;p;p=p->next)
    if (p->id==id) return p->name;
  return NIL;
}
static int isStripped(W id) {
  for (CompiledUnit *p=compiledUnits;p;p=p->next)
    if (p->id==id) return p->stripped;
  return 0;
}
static const char *compiledName(W id) {
  consecutiveLoads=0;
  for (CompiledUnit *p=compiledUnits;p;p=p->next)
    if (p->id==id) return S(p->display)->data;
  return "?";
}
static void markCompiled(void) {
  for (CompiledUnit *p=compiledUnits;p;p=p->next) {
    mark(p->source); mark(p->name); mark(p->display);
    for (size_t i=0;i<p->code->nconstants;i++) mark(p->code->constants[i]);
  }
}
static void closeCompiled(void) {
  while (compiledUnits) {
    CompiledUnit *p=compiledUnits;
    compiledUnits=p->next;
    dlclose(p->handle);
    free(p);
  }
}
static int writeInput(const char *file,W value) {
  FILE *fp=fopen(file,"wb");
  if (!fp) return 0;
  size_t n=fwrite(S(value)->data,1,S(value)->len,fp);
  return fclose(fp)==0 && n==S(value)->len;
}
static W compilerError(const char *file,const char *fallback) {
  FILE *fp=fopen(file,"rb");
  if (!fp) return text(fallback);
  W err=readAll(fp);
  fclose(fp);
  return IS(err,STR) && S(err)->len ? err : text(fallback);
}
static W freshFunction(CompiledUnit *p,W globals,size_t index) {
  const NativeCode *code=p->code;
  if (index>=code->count) return two(NIL,text("missing function in native chunk"));
  int count=code->info[index].upvalues;
  W fn=ownedClosure(p,code->functions[index],count);
  for (int i=0;i<count;i++) capture(fn,i,cell(i==0?globals:NIL));
  return one(fn);
}
static W compileUnit(W src,W name,W globals,size_t index,int stripped,int defer) {
  /* Share code and immutable literals, never the _ENV cell. */
  for (CompiledUnit *p=compiledUnits;p;p=p->next)
    if (stripped==p->stripped && same(src,p->source) && same(name,p->name))
      return freshFunction(p,globals,index);

  char dir[]="/tmp/nula-load-XXXXXX";
  if (!mkdtemp(dir)) return two(NIL,text("cannot create compiler directory"));
  char path[128];
  W error=NIL;
  void *handle=NULL;
  const NativeCode *code=NULL;
  W id=compiledUnits ? compiledUnits->id-1 : -1;
  snprintf(path,sizeof path,"%s/input.lua",dir);
  if (!writeInput(path,src)) error=text("cannot write compiler input");
  snprintf(path,sizeof path,"%s/name",dir);
  if (!error && !writeInput(path,name)) error=text("cannot write chunk name");
  if (!error) {
    /* Use a fixed executable and argument vector. Source and chunk name
     * travel in separate binary files and never enter a shell command. */
    pid_t pid=fork();
    if (pid==0) {
      if (chdir(dir)) _exit(126);
      execl(compilerPath,compilerPath,defer?"--check-chunk-v2":"--build-chunk-v2",(char *)NULL);
      _exit(127);
    }
    int status=0;
    pid_t child=-1;
    if (pid>0) do child=waitpid(pid,&status,0); while (child<0 && errno==EINTR);
    if (child<0 || !WIFEXITED(status) || WEXITSTATUS(status)) {
      snprintf(path,sizeof path,"%s/diagnostic",dir);
      error=compilerError(path,"cannot run nulac compiler worker");
    }
  }
  if (!error && !defer) {
    snprintf(path,sizeof path,"%s/chunk.so",dir);
    handle=dlopen(path,RTLD_NOW|RTLD_LOCAL);
    if (!handle) error=text(dlerror());
    else {
      InstallChunk install=(InstallChunk)dlsym(handle,"install_leng_v2");
      if (install) code=install(&hostOps,sizeof hostOps,id);
      if (!code) error=text("incompatible compiler worker");
    }
  }
  const char *files[]={"input.lua","name","diagnostic","chunk.c.nif","chunk.c","chunk.so",NULL};
  for (int i=0;files[i];i++) {
    snprintf(path,sizeof path,"%s/%s",dir,files[i]);
    unlink(path);
  }
  rmdir(dir);
  if (error) {
    if (handle) dlclose(handle);
    return two(NIL,error);
  }
  if (defer) {
    /* Only _ENV is visible to the debug library. The source and name
     * occupy two private, GC-traced slots until the first call. */
    W fn=closure(deferredBody,3);
    F(fn)->n=1;
    capture(fn,0,cell(globals));
    capture(fn,1,src);
    capture(fn,2,name);
    return one(fn);
  }
  CompiledUnit *p=checked(malloc(sizeof *p));
  *p=(CompiledUnit){compiledUnits,src,name,sourceName(name),id,0,stripped,handle,code};
  compiledUnits=p;
  if (stripped) {
    for (size_t i=0;i<code->count;i++) {
      code->info[i].lines=NULL;
    }
  }
  if (!gcStopped && ++sinceCollect>=16) { requestCollection(); sinceCollect=0; }
  return freshFunction(p,globals,index);
}
static W compileText(W src,W name,W globals) {
  /* When a program probes many different sources without ever calling
   * them, check syntax now and pay for native linking only on demand. */
  int defer=consecutiveLoads>=4;
  if (!defer) consecutiveLoads++;
  W fn=compileUnit(src,name,globals,0,0,defer), message=fn ? NIL : resultAt(1);
  if (!IS(message,STR) || strcmp(S(message)->data,"C stack overflow")) return fn;
  /* Too much nesting is an error of the running function in Lua, so its
   * message handler sees it, or the one of the command line. */
  if (!trap) message=messageWithTrace(message);
  else if (trap->handler) message=errorHandler(trap->handler,message);
  return two(NIL,message);
}
static void materialize(W fn) {
  if (!IS(fn,FN) || (F(fn)->fn!=deferredBody && F(fn)->fn!=d_numberChunk)) return;
  W count=nr, first=results[0];
  W name=F(fn)->fn==d_numberChunk ? env(fn,1) : env(fn,2);
  W fresh=compileUnit(env(fn,1),name,NIL,0,0,0);
  if (!fresh) raiseval(resultAt(1));
  F(fn)->owner=F(fresh)->owner;
  F(fn)->owner->refs++;
  F(fn)->fn=F(fresh)->fn;
  nr=count;
  results[0]=first;
}
static W deferredBody(W fn,W count,W *args) {
  materialize(fn);
  return F(fn)->fn(fn,count,args);
}
