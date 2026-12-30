#ifdef NULA_DYNAMIC_LOAD
static W compileText(W src,W name,W globals);
static W loadBinary(W src,W name,W globals);
static int isStripped(W id);
static void markCompiled(void);
static const FunctionInfo *compiledInfo(Body fn);
static const char *compiledName(W unit);
static W compiledSource(W unit);
static W originalSource(W unit);
#endif
static const FunctionInfo *bodyInfo(Body fn);
static const char *localName(Body fn,W index,W line) {
  const FunctionInfo *f=bodyInfo(fn);
  if (!f || index<0 || index>=f->slots) return NULL;
#ifdef NULA_DYNAMIC_LOAD
  if (f->unit<0 && isStripped(f->unit)) return line ? "(temporary)" : NULL;
#endif
  const LocalInfo *slot=f->locals+index;
  if (line && (line<slot->first || line>slot->last)) return NULL;
  return slot->name;
}
static int localCaptured(Body fn,W index) {
  const FunctionInfo *f=bodyInfo(fn);
  return f && index>=0 && index<f->slots && f->locals[index].captured;
}
static const char *upvalueName(Body fn,W index) {
  const FunctionInfo *f=bodyInfo(fn);
#ifdef NULA_DYNAMIC_LOAD
  if (f && f->unit<0 && isStripped(f->unit) && index>=0 && index<f->upvalues) return "(no name)";
#endif
  return f && index>=0 && index<f->upvalues ? f->names[index] : NULL;
}
static int debugFunction(Body fn,W info,const char *what) {
  const FunctionInfo *f=bodyInfo(fn);
  if (!f) return 0;
  if (strchr(what,'L')) {
    W lines=table();
    if (f->lines) for (const int *p=f->lines;*p;p++) putraw(lines,integer(*p),YES);
    putraw(info,text("activelines"),lines);
  }
  if (strchr(what,'u')) {
    putraw(info,text("nparams"),integer(f->params));
    putraw(info,text("isvararg"),BOOL(f->vararg));
  }
  if (strchr(what,'S')) {
    W src=text(chunkName(f->unit));
#ifdef NULA_DYNAMIC_LOAD
    putraw(info,text("source"),f->unit<0 ? compiledSource(f->unit) : originalSource(f->unit));
#else
    putraw(info,text("source"),cat(text("@"),src));
#endif
    putraw(info,text("short_src"),src);
    putraw(info,text("what"),text(f->line?"Lua":"main"));
    putraw(info,text("linedefined"),integer(f->line));
    putraw(info,text("lastlinedefined"),integer(f->line?f->last:0));
  }
  return 1;
}
static W here(W id,W line) {
  const char *path=chunkName(id);
#ifdef NULA_DYNAMIC_LOAD
  if (id<0 && isStripped(id)) line=-1;
#endif
  int changed=sourcePath!=path || sourceLine!=line;
  sourcePath=path;
  sourceLine=line;
#ifndef NULA_NO_HOOKS
  if (__builtin_expect(hooksActive,0) && (changed || jumpedBack)) {
    jumpedBack=0;
    debugLine();
  }
#endif
  return NIL;
}
static W located(W value) {
  if (!sourceLine || !sourcePath || !IS(value,STR)) return value;
  char where[128];
  size_t len=strlen(sourcePath);
  const char *tail=len>59 ? sourcePath+len-56 : sourcePath;
  snprintf(where,sizeof where,"%s%s:%lld: ",len>59?"...":"",tail,(long long)sourceLine);
  return cat(text(where),value);
}
static _Noreturn void failAt(const char *msg) { raiseval(located(text(msg))); }

static W scopeDepth(void) { return closeDepth; }
static W deferClose(W value,W name) {
  if (truth(value) && !IS(value,FILEOBJ) && !meta(value,"__close")) {
    if (sourceLine<0) name=text("(temporary)");   /* a stripped function */
    W message=cat(text("variable '"),cat(name,text("' got a non-closable value")));
    raiseval(located(message));
  }
  W item=closure(NULL,2);
  capture(item,0,value);
  capture(item,1,closeStack);
  closeStack=item;
  closeDepth++;
  return NIL;
}
static W popCloser(void) {
  W value=env(closeStack,0);
  closeStack=env(closeStack,1);
  closeDepth--;
  return value;
}
static void closeValue(W value,W error) {
  if (IS(value,FILEOBJ)) {
    if (B(value)->file) d_close(0,1,&value);
  } else if (truth(value)) {
    W close=meta(value,"__close");
    if (!close) failAt("attempt to call a nil value (metamethod 'close')");
    if (nativeDepth+nonYieldable>=NATIVE_LIMIT) fail("C stack overflow");
    callMeta(close,value,error,"__close");
  }
}
static W closeOne(W value,W error,W handler) {
  int locked=nonYieldable, nesting=nativeDepth, overflow=overflowed;
  unsigned base=registerBase;
  Trap frame;
  enterTrap(&frame,trap,traceTop,0);
  if (setjmp(frame.jump)) {
    trap=frame.outer;
    nonYieldable=locked;
    nativeDepth=nesting;
    registerBase=base;
    overflowed=overflow;
    return handler ? errorHandler(handler,thrown) : thrown;
  }
  closeValue(value,error);
  trap=frame.outer;
  return error;
}
static W runClosersHandled(W depth,W error,W handler) {
  while (closeDepth>depth) error=closeOne(popCloser(),error,handler);
  return error;
}
static W runClosers(W depth,W error) { return runClosersHandled(depth,error,NIL); }
static W leaveScope(W depth) {
  /* An error leaves from here, so a traceback shows the metamethod. Who
   * catches it closes the variables that remain. */
  while (closeDepth>depth) closeValue(popCloser(),NIL);
  return NIL;
}
static W returnClosed(W depth) {
  W count=nr;
  W local[count<256?count+1:1];
  W *copy=count<256 ? local : (W *)(OBJ(allocobj(SCRATCH,sizeof(Obj)+count*sizeof(W)))+1);
  memcpy(copy,results,count*sizeof(W));
  leaveScope(depth);
  return give(count,copy,0);
}

static W chunk(Body body,W globals) {
  W fn=closure(body,1);
  capture(fn,0,cell(globals));
  return fn;
}
static void bundle(W name,W path,Body body) {
  putraw(loaders,name,chunk(body,library));
  putraw(paths,name,path);
}
BUILTIN(searchPreload) {
  W name=strval(A(0)), fn=raw(preload,name);
  return fn ? two(fn,text(":preload:")) :
    one(cat(text("no field package.preload['"),cat(name,text("']"))));
}
BUILTIN(searchBundle) {
  W name=strval(A(0)), fn=raw(loaders,name);
  if (fn) return two(fn,raw(paths,name));
  W error=raw(moduleErrors,name);
  if (error) raiseval(error);
  return one(cat(text("no bundled module '"),cat(name,text("'"))));
}
static W substitute(W source,W separator,W replacement) {
  size_t n=S(separator)->len;
  if (!n) return source;
  const char *p=S(source)->data;
  size_t left=S(source)->len;
  Buffer b={0};
  while (left>=n) {
    if (!memcmp(p,S(separator)->data,n)) {
      appendStr(&b,replacement);
      p+=n;
      left-=n;
    } else {
      append(&b,p++,1);
      left--;
    }
  }
  append(&b,p,left);
  return built(&b);
}
BUILTIN(searchpath) {
  /* Lua checks the last argument first. */
  W replacement=A(3)?needText("package.searchpath",4,n,a):text("/");
  W sep=A(2)?needText("package.searchpath",3,n,a):text(".");
  W path=needText("package.searchpath",2,n,a);
  W name=needText("package.searchpath",1,n,a);
  W relative=substitute(name,sep,replacement);
  W candidates=substitute(path,text("?"),relative);
  const char *at=cstr(candidates);
  Buffer message={0};
  for (;;) {
    const char *end=strchr(at,';');
    W file=bytes(at,end?(size_t)(end-at):strlen(at));
    if (!access(cstr(file),R_OK)) return one(file);
    if (message.len) append(&message,"\n\t",2);
    append(&message,"no file '",9);
    appendStr(&message,file);
    append(&message,"'",1);
    if (!end) break;
    at=end+1;
  }
  return two(NIL,built(&message));
}
BUILTIN(loadlib) {
  return give(3,(W[]){NIL,text("dynamic libraries are unavailable in native executables"),text("absent")},0);
}
BUILTIN(require) {
  W name=needText("require",1,n,a), old=raw(loaded,name);
  if (truth(old)) return one(old);
  W searchers=lookup(packageTable,"searchers");
  if (!IS(searchers,TABLE)) fail("'package.searchers' must be a table");
  W loader=NIL,info=NIL;
  Buffer messages={0};
  for (W i=1;;i++) {
    W search=raw(searchers,integer(i));
    if (!search) {
      W failure=cat(text("module '"),cat(name,text("' not found:")));
      raiseval(located(cat(failure,built(&messages))));
    }
    loader=invoke(search,1,&name,0);
    if (IS(loader,FN)) { info=resultAt(1); break; }
    if (IS(loader,STR) || tag(loader)==INT || tag(loader)==FLOAT) {
      append(&messages,"\n\t",2);
      appendStr(&messages,strval(loader));
    }
  }
  W value=call2(loader,name,info);
  if (!value) {
    value=raw(loaded,name);
    if (!value) value=YES;
  }
  putraw(loaded,name,value);
  return two(value,info);
}
static W sourceName(W name) {
  const char *str=S(name)->data;
  size_t len=S(name)->len;
  if (len && str[0]=='=') return bytes(str+1,len>60?59:len-1);
  if (len && str[0]=='@') return len<=60 ? bytes(str+1,len-1) : cat(text("..."),bytes(str+len-56,56));
  size_t used=strcspn(str,"\n");
  if (used>45) used=45;
  return cat(text("[string \""),cat(bytes(str,used),text(used<len||used==45?"...\"]":"\"]")));
}
/* A literal number can be bound to a precompiled constant-returning
 * closure even when its decimal spelling was supplied at run time. */
#ifdef NULA_DYNAMIC_LOAD
BUILTIN(numberChunk) { return one(env(self,2)); }
#else
BUILTIN(numberChunk) { return one(env(self,0)); }
#endif
static W numberChunk(W src,W globals) {
  const char *str=S(src)->data;
  size_t len=S(src)->len;
  if (len<=7 || memcmp(str,"return",6) || !isspace((unsigned char)str[6])) return NIL;
  const char *p=str+6;
  while (isspace((unsigned char)*p)) p++;
  if (!isdigit((unsigned char)*p) && *p!='.') return NIL;
  W number=parseNumber(bytes(p,len-(p-str)));
  if (!number) return NIL;
#ifdef NULA_DYNAMIC_LOAD
  W fn=closure(d_numberChunk,3);
  F(fn)->n=1;
  capture(fn,0,cell(globals));
  capture(fn,1,src);
  capture(fn,2,number);
#else
  W fn=closure(d_numberChunk,1);
  capture(fn,0,number);
#endif
  return fn;
}
static W readerFailure(W error,int top) {
  if (top) {
    error=messageWithTrace(error);
    if (traceTop) traceTop->unwound=NIL;
  }
  return two(NIL,error);
}
static W readSource(W reader) {
  int top=trap==NULL;
  Buffer b={0};
  for (;;) {
    nonYieldable++;
    W ok=protectWithTrace(1,&reader,1,top);
    nonYieldable--;
    W next=resultAt(1);
    if (ok==NO) return readerFailure(next,top);
    if (!next) break;
    if (!IS(next,STR) && tag(next)!=INT && tag(next)!=FLOAT) {
      return readerFailure(located(text("reader function must return a string")),top);
    }
    next=strval(next);
    if (!S(next)->len) break;
    appendStr(&b,next);
  }
  return built(&b);
}
/* The name of a chunk ends at its first zero byte. */
static W chunkLabel(W name) {
  size_t len=strlen(S(name)->data);
  return len==S(name)->len ? name : bytes(S(name)->data,len);
}
BUILTIN(load) {
  W src=A(0);
  W modeArg=A(2) ? needText("load",3,n,a) : NIL;
  W chunkNameArg=A(1) ? needText("load",2,n,a) : NIL;
  int reader=IS(src,FN);
  if (!reader && tag(src)!=INT && tag(src)!=FLOAT && !IS(src,STR)) expected("load",1,"function",n,a);
  if (reader) {
    src=readSource(src);
    if (!src) return NIL;
  } else src=strval(src);
  W name=chunkLabel(chunkNameArg ? chunkNameArg : reader ? text("=(load)") : src);
  const char *mode=modeArg ? cstr(modeArg) : "bt";
  int binary=S(src)->len && S(src)->data[0]==27;
  if (!strchr(mode,binary?'b':'t')) {
    W reason=text(binary?"attempt to load a binary chunk (mode is '":"attempt to load a text chunk (mode is '");
    return two(NIL,cat(reason,cat(text(mode),text("')"))));
  }
#ifdef NULA_DYNAMIC_LOAD
  if (binary) return loadBinary(src,name,n>=4?a[3]:library);
  /* The same text with a different source name has different debug data. */
  if (reader || A(1)) return compileText(src,name,n>=4?a[3]:library);
#endif
  W compiled=raw(sources,src);
  if (compiled) return one(chunk(F(compiled)->fn,n>=4?a[3]:library));
  W err=raw(syntaxErrors,src);
  if (err) return two(NIL,cat(sourceName(name),err));
#ifdef NULA_DYNAMIC_LOAD
  W literal=numberChunk(src,n>=4?a[3]:library);
  if (literal) return one(literal);
  return compileText(src,name,n>=4?a[3]:library);
#else
  if (parseNumber(src)) {
    W message=cat(text(":1: unexpected symbol near '"),cat(src,text("'")));
    return two(NIL,cat(sourceName(name),message));
  }
  W literal=numberChunk(src,n>=4?a[3]:library);
  return literal ? one(literal) : two(NIL,text("chunk not available in native executable"));
#endif
}
#ifdef NULA_DYNAMIC_LOAD
/* File readers accept a BOM and a leading interpreter line. A skipped
 * line still contributes its newline to the source line numbers. */
static W loadSourceFile(W path,W globals,const char *mode) {
  FILE *fp=path ? fopen(cstr(path),"rb") : stdin;
  if (!fp) {
    W reason=text(strerror(errno));
    return two(NIL,cat(text("cannot open "),cat(path,cat(text(": "),reason))));
  }
  W input=readAll(fp);
  int bad=ferror(fp) ? errno : 0;
  if (path) fclose(fp);
  if (bad) return two(NIL,cat(text("cannot read "),cat(path?path:text("stdin"),cat(text(": "),text(strerror(bad))))));
  const char *s=S(input)->data;
  size_t len=S(input)->len, at=0;
  if (len>=3 && !memcmp(s,"\xEF\xBB\xBF",3)) at=3;
  if (at<len && s[at]=='#') {
    while (at<len && s[at]!='\n') at++;
    if (at+1<len && s[at+1]==27) at++;
  }
  int binary=at<len && s[at]==27;
  if (!strchr(mode,binary?'b':'t')) {
    W why=text(binary?"attempt to load a binary chunk (mode is '":"attempt to load a text chunk (mode is '");
    return two(NIL,cat(why,cat(text(mode),text("')"))));
  }
  W name=path ? cat(text("@"),path) : text("=stdin");
  W source=at?bytes(s+at,len-at):input;
  return binary ? loadBinary(source,name,globals) : compileText(source,name,globals);
}
BUILTIN(searchSource) {
  W fn=d_searchBundle(0,n,a);
  if (IS(fn,FN)) return fn;
  W path=lookup(packageTable,"path");
  if (!IS(path,STR)) failAt("'package.path' must be a string");
  W file=d_searchpath(0,2,(W[]){A(0),path});
  if (!file) return one(resultAt(1));
  W loader=loadSourceFile(file,library,"bt");
  if (!loader) {
    W message=resultAt(1);
    W prefix=cat(text("error loading module '"),cat(a[0],text("' from file '")));
    raiseval(cat(prefix,cat(file,cat(text("':\n\t"),message))));
  }
  return two(loader,file);
}
/* Report paths for native extensions but never load a Lua C module.
 * A custom searcher can still provide the requested implementation. */
static W searchCPath(W name) {
  W path=lookup(packageTable,"cpath");
  if (!IS(path,STR)) fail("'package.cpath' must be a string");
  if (!S(path)->len) return none();
  W file=d_searchpath(0,2,(W[]){name,path});
  return file ? one(text("Lua C modules are unavailable")) : one(resultAt(1));
}
BUILTIN(searchC) { return searchCPath(A(0)); }
BUILTIN(searchRoot) {
  W name=A(0);
  const char *dot=strchr(cstr(name),'.');
  if (!dot) return none();
  return searchCPath(bytes(cstr(name),dot-cstr(name)));
}
#endif
BUILTIN(loadfile) {
#ifdef NULA_DYNAMIC_LOAD
  W path=A(0)?needText("loadfile",1,n,a):NIL;
  if (!path || access(cstr(path),F_OK)==0 || (!raw(fileSources,path) && !raw(fileErrors,path)))
    return loadSourceFile(path,n>=3?a[2]:library,A(1)?cstr(needText("loadfile",2,n,a)):"bt");
#else
  if (!A(0)) return two(NIL,text("stdin not available as a native chunk"));
  W path=needText("loadfile",1,n,a);
#endif
  if (A(1) && !strchr(cstr(needText("loadfile",2,n,a)),'t'))
    return two(NIL,cat(text("attempt to load a text chunk (mode is '"),cat(strval(a[1]),text("')"))));
  W compiled=raw(fileSources,path);
  if (compiled) return one(chunk(F(compiled)->fn,n>=3?a[2]:library));
  W err=raw(fileErrors,path);
  if (err) return two(NIL,err);
  if (access(cstr(path),R_OK)!=0) {
    W reason=text(strerror(errno));
    return two(NIL,cat(text("cannot open "),cat(path,cat(text(": "),reason))));
  }
  return two(NIL,text("file not bundled in native executable"));
}
BUILTIN(dofile) {
  if (A(0)) needText("dofile",1,n,a);
  W fn=d_loadfile(self,n?1:0,a);
  if (!fn) raiseval(resultAt(1));
  return invoke(fn,0,NULL,0);
}
static void member(W table,const char *name,Body fn) {
  putraw(table,text(name),closure(fn,0));
}
static void installModules(void) {
  W package=packageTable=table();
  putraw(library,text("arg"),table());
  putraw(library,text("_G"),library);
  putraw(library,text("_VERSION"),text("Lua 5.4"));
  putraw(library,text("package"),package);
  loaded=table(); preload=table(); loaders=table(); paths=table();
  sources=table(); syntaxErrors=table();
  fileSources=table(); fileErrors=table(); moduleErrors=table();
  putraw(package,text("loaded"),loaded);
  putraw(package,text("preload"),preload);
  W searchers=sizedTable(2,0);
  putraw(searchers,integer(1),closure(d_searchPreload,0));
#ifdef NULA_DYNAMIC_LOAD
  putraw(searchers,integer(2),closure(d_searchSource,0));
  putraw(searchers,integer(3),closure(d_searchC,0));
  putraw(searchers,integer(4),closure(d_searchRoot,0));
#else
  putraw(searchers,integer(2),closure(d_searchBundle,0));
#endif
  putraw(package,text("searchers"),searchers);
  member(package,"searchpath",d_searchpath);
  member(package,"loadlib",d_loadlib);
  putraw(package,text("path"),text("./?.lua;./?/init.lua"));
  putraw(package,text("cpath"),text(""));
  putraw(package,text("config"),text("/\n;\n?\n!\n-\n"));
  const char *names[]={"_G","package","string","table","math","io","os","coroutine","utf8","debug",NULL};
  for (int i=0;names[i];i++) putraw(loaded,text(names[i]),lookup(library,names[i]));
  member(library,"require",d_require);
  member(library,"load",d_load);
  member(library,"loadfile",d_loadfile);
  member(library,"dofile",d_dofile);
}
static void markExtra(void) {
  mark(mainFn); mark(arguments); mark(loaded); mark(preload); mark(loaders);
  mark(paths); mark(sources); mark(syntaxErrors); mark(closeStack);
  mark(packageTable); mark(fileSources); mark(fileErrors); mark(moduleErrors);
  markFiles(); markDebug();
#ifdef NULA_DYNAMIC_LOAD
  markCompiled();
#endif
}
static W argumentCount;
static void enterMain(void) {
  invoke(mainFn,argumentCount,T(arguments)->array,0);
}
static W runMain(int argc,NC8 **argv) {
  programName=(const char *)argv[0];
  mainFn=chunk(mainBody(),library);
  W args=lookup(library,"arg");
  putraw(args,integer(0),text(chunkName(0)));
  argumentCount=argc-1;
  arguments=sizedTable(argumentCount,0);
  for (int i=1;i<argc;i++) {
    W value=text((const char *)argv[i]);
    putraw(args,integer(i),value);
    putraw(arguments,integer(i),value);
  }
  /* Deep non-tail recursion needs more space than the usual 8 MiB
   * process stack. A separate demand-paged stack leaves the process
   * limits untouched. Use the original stack if allocation fails. */
  ucontext_t caller,code;
  /* Unoptimized or traced bodies have larger native frames. The
   * address range is reserved here, pages are committed only on use. */
#if !defined(__OPTIMIZE__) || defined(NULA_TRACE_FRAMES)
  size_t size=512*1024*1024;
#else
  size_t size=256*1024*1024;
#endif
  void *stack=malloc(size);
  while (!stack && size>64*1024*1024) stack=malloc(size/=2);
  if (!stack || getcontext(&code)) {
    free(stack);
    mainStackTop=(uintptr_t)__builtin_frame_address(0);
    return invoke(mainFn,argc-1,T(arguments)->array,0);
  }
  code.uc_stack.ss_sp=stack;
  code.uc_stack.ss_size=size;
  code.uc_link=&caller;
  makecontext(&code,enterMain,0);
  uintptr_t oldBottom=stackBottom;
  stackBottom=(uintptr_t)stack+131072;
  mainStackTop=(uintptr_t)stack+size;
  if (swapcontext(&caller,&code)) fail("cannot enter native chunk");
  stackBottom=oldBottom;
  mainStackTop=0;
  free(stack);
  return NIL;
}
