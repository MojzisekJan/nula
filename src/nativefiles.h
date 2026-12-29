/* Standard streams belong to the process. All other streams have a
 * single owner, whether closed by Lua, a for loop or the collector. */
static W defaultIn,defaultOut;
static void mark(W x);
static W osFileResult(int success,const char *name);
static W osExecResult(int status);
static void member(W table,const char *name,Body fn);
typedef struct { Box box; int pipe; } Stream;
static W stream(FILE *fp,int pipe) {
  if (!fp) return NIL;
  W x=allocobj(FILEOBJ,sizeof(Stream));
  B(x)->file=fp;
  PTR(Stream,x)->pipe=pipe;
  return x;
}
static void markFiles(void) { mark(defaultIn); mark(defaultOut); }
static FILE *handle(W x) {
  if (!IS(x,FILEOBJ)) failAt("FILE* expected");
  if (!B(x)->file) failAt("attempt to use a closed file");
  return B(x)->file;
}
static int standard(FILE *fp) { return fp==stdin || fp==stdout || fp==stderr; }
static int closeFile(W v) {
  FILE *fp=B(v)->file;
  B(v)->file=NULL;
  return PTR(Stream,v)->pipe ? pclose(fp) : fclose(fp);
}
static void releaseFile(W v) {
  if (B(v)->file && !standard(B(v)->file)) closeFile(v);
}
static W openfile(W name,const char *mode) {
  const char *path=cstr(name);
  FILE *fp=fopen(path,mode);
  if (!fp) {
    W message=text(strerror(errno));
    raiseval(located(cat(text("cannot open file '"),cat(name,cat(text("' ("),cat(message,text(")")))))));
  }
  return stream(fp,0);
}
BUILTIN(open) {
  const char *path=cstr(needText("io.open",1,n,a));
  const char *mode=A(1)?cstr(needText("io.open",2,n,a)):"r";
  const char *rest=*mode ? mode+1 : mode;
  if (*rest=='+') rest++;
  if (!*mode || !strchr("rwa",*mode) || rest[strspn(rest,"b")])
    badarg("io.open",2,"invalid mode");
  W f=stream(fopen(path,mode),0);
  return f ? one(f) : osFileResult(0,path);
}
BUILTIN(popen) {
  const char *cmd=cstr(needText("io.popen",1,n,a));
  const char *mode=A(1)?cstr(needText("io.popen",2,n,a)):"r";
  if (strcmp(mode,"r") && strcmp(mode,"w")) badarg("io.popen",2,"invalid mode");
  fflush(NULL);
  W f=stream(popen(cmd,mode),1);
  return f ? one(f) : osFileResult(0,cmd);
}
BUILTIN(tmpfile) {
  W f=stream(tmpfile(),0);
  return f ? one(f) : osFileResult(0,NULL);
}
BUILTIN(close) {
  W x=A(0)?a[0]:defaultOut;
  if (!IS(x,FILEOBJ)) expected("close",1,"FILE*",n,a);
  if (standard(handle(x))) return two(NIL,text("cannot close standard file"));
  int status=closeFile(x);
  return PTR(Stream,x)->pipe ? osExecResult(status) : osFileResult(status==0,NULL);
}
BUILTIN(fileType) {
  if (!n) badarg("type",1,"value expected");
  return one(IS(a[0],FILEOBJ)?text(B(a[0])->file?"file":"closed file"):NIL);
}
static W useFile(W *current,W v,const char *mode) {
  if (v) {
    if (IS(v,FILEOBJ)) { handle(v); *current=v; }
    else *current=openfile(strval(v),mode);
  }
  return one(*current);
}
BUILTIN(input) { return useFile(&defaultIn,A(0),"r"); }
BUILTIN(output) { return useFile(&defaultOut,A(0),"w"); }
static W outputFile(void) {
  if (!B(defaultOut)->file) failAt("default output file is closed");
  return defaultOut;
}
static W inputFile(void) {
  if (!B(defaultIn)->file) failAt("default input file is closed");
  return defaultIn;
}
BUILTIN(flush) { return osFileResult(fflush(handle(A(0)))==0,NULL); }
BUILTIN(ioflush) { return osFileResult(fflush(handle(outputFile()))==0,NULL); }
static W writeFile(W f,W n,W *a) {
  FILE *fp=handle(f);
  for (W i=0;i<n;i++) {
    if (IS(a[i],FLOAT)) {
      if (fprintf(fp,"%.14g",B(a[i])->f)<0) return osFileResult(0,NULL);
    } else {
      Str *s=S(needText("write",i+1,n,a));
      if (fwrite(s->data,1,s->len,fp)!=s->len) return osFileResult(0,NULL);
    }
  }
  return one(f);
}
BUILTIN(write) { if (!n) failAt("FILE* expected"); return writeFile(a[0],n-1,a+1); }
BUILTIN(iowrite) { return writeFile(outputFile(),n,a); }
static _Noreturn void fileOption(const char *fn,const char *mode) {
  char msg[256];
  snprintf(msg,sizeof msg,"invalid option '%s'",mode);
  badarg(fn,2,msg);
}
BUILTIN(seek) {
  FILE *fp=handle(A(0));
  const char *s=A(1)?cstr(needText("seek",2,n,a)):"cur";
  int whence=!strcmp(s,"set")?SEEK_SET:!strcmp(s,"end")?SEEK_END:SEEK_CUR;
  if (whence==SEEK_CUR && strcmp(s,"cur")) fileOption("seek",s);
  if (fseeko(fp,A(2)?needInteger("seek",3,n,a):0,whence)) return osFileResult(0,NULL);
  return one(integer(ftello(fp)));
}
BUILTIN(setvbuf) {
  FILE *fp=handle(A(0));
  const char *s=cstr(needText("setvbuf",2,n,a));
  int mode=!strcmp(s,"no")?_IONBF:!strcmp(s,"line")?_IOLBF:_IOFBF;
  if (mode==_IOFBF && strcmp(s,"full")) fileOption("setvbuf",s);
  return osFileResult(setvbuf(fp,NULL,mode,A(2)?needInteger("setvbuf",3,n,a):BUFSIZ)==0,NULL);
}
static W readAll(FILE *fp) {
  Buffer b={0};
  char buf[8192];
  size_t r;
  while ((r=fread(buf,1,sizeof buf,fp))) append(&b,buf,r);
  return built(&b);
}
/* Consume only a single numeral, leaving the following byte for read. */
static W readNumber(FILE *fp) {
  char buf[201];
  size_t len=0;
  int c,hex=0,digits=0;
  do c=getc(fp); while (isspace(c));
#define TAKE() do { if (len>=sizeof(buf)-1) { ungetc(c,fp); return NIL; } buf[len++]=c; c=getc(fp); } while (0)
  if (c=='+' || c=='-') TAKE();
  if (c=='0') {
    TAKE();
    if (c=='x'||c=='X') { hex=1; TAKE(); }
    else digits=1;
  }
#define DIGITS() while (hex?isxdigit(c):isdigit(c)) { digits=1; TAKE(); }
  DIGITS()
  if (c=='.') {
    TAKE();
    DIGITS()
  }
#undef DIGITS
  if (digits && tolower(c)==(hex?'p':'e')) {
    TAKE();
    if (c=='+' || c=='-') TAKE();
    while (isdigit(c)) TAKE();
  }
#undef TAKE
  if (c!=EOF) ungetc(c,fp);
  return len ? parseNumber(bytes(buf,len)) : NIL;
}
/* Read what the argument with this number asks for. */
static W readpart(FILE *fp,int index,W n,W *a) {
  W format=A(index-1);
  if (tag(format)==INT || tag(format)==FLOAT) {
    W size=needInteger("read",index,n,a);
    if (size<0 || size>INT_MAX) failAt("invalid read size");
    if (!size) {
      int c=getc(fp);
      if (c==EOF) return NIL;
      ungetc(c,fp);
      return newstr(0);
    }
    W v=newstr(size);
    S(v)->len=fread(S(v)->data,1,size,fp);
    S(v)->data[S(v)->len]=0;
    return S(v)->len ? v : NIL;
  }
  const char *s=n ? cstr(needText("read",index,n,a)) : "l";
  if (*s=='*') s++;
  if (*s=='n') return readNumber(fp);
  if (*s=='a') return readAll(fp);
  if (*s!='l' && *s!='L') badarg("read",index,"invalid format");
  char *line=NULL;
  size_t cap=0;
  ssize_t len=getline(&line,&cap,fp);
  if (len>0 && *s=='l' && line[len-1]=='\n') len--;
  W v=len<0 ? NIL : bytes(line,len);
  free(line);
  return v;
}
static W readFileParts(W f,W count,W *formats,int first) {
  FILE *fp=handle(f);
  clearerr(fp);
  if (count>MAXVALUES) failAt("too many results");
  W i=0;
  do {
    W v=readpart(fp,first+i,count?count+first-1:0,formats-(first-1));
    if (ferror(fp)) return osFileResult(0,NULL);
    results[i++]=v;
    if (!v) break;
  } while (i<count);
  nr=i;
  return results[0];
}
BUILTIN(read) { if (!n) failAt("FILE* expected"); return readFileParts(a[0],n-1,a+1,2); }
BUILTIN(ioread) { return readFileParts(inputFile(),n,a,1); }
BUILTIN(lineIter) {
  W f=env(self,0);
  if (!B(f)->file) failAt("file is already closed");
  W value=readFileParts(f,F(self)->n-2,F(self)->env+2,1);
  if (value) return value;
  if (nr>1) raiseval(resultAt(1));
  if (env(self,1)) d_close(0,1,&f);
  return none();
}
BUILTIN(lines) {
  int owned=A(0) && !IS(a[0],FILEOBJ);
  W f=owned ? openfile(strval(a[0]),"r") : A(0)?a[0]:inputFile();
  handle(f);
  W count=n>0?n-1:0;
  if (count>250) badarg("?",252,"too many arguments");
  W iter=closure(d_lineIter,2+count);
  capture(iter,0,f);
  capture(iter,1,owned?YES:NIL);
  for (W i=0;i<count;i++) capture(iter,2+i,a[1+i]);
  return owned ? give(4,(W[]){iter,NIL,NIL,f},0) : one(iter);
}
static void installFiles(W io) {
  putraw(io,text("stdin"),defaultIn=stream(stdin,0));
  putraw(io,text("stdout"),defaultOut=stream(stdout,0));
  putraw(io,text("stderr"),stream(stderr,0));
  member(io,"read",d_ioread);
  member(io,"write",d_iowrite);
  member(io,"flush",d_ioflush);
  member(io,"type",d_fileType);
  member(io,"input",d_input);
  member(io,"output",d_output);
  member(io,"tmpfile",d_tmpfile);
  member(io,"popen",d_popen);
  member(io,"close",d_close);
  member(filemethods,"flush",d_flush);
  member(filemethods,"setvbuf",d_setvbuf);
}
