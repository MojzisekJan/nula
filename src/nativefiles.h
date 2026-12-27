static FILE *handle(W x) {
  if (!IS(x,FILEOBJ) || !B(x)->file) fail("open file expected");
  return B(x)->file;
}
static W openfile(W name,const char *mode) {
  if (!*mode || !strchr("rwa",*mode) || strspn(mode+1,"+b")!=strlen(mode+1))
    fail("invalid mode");
  FILE *fp=fopen(cstr(name),mode);
  if (!fp) return NIL;
  W x=box(FILEOBJ,0);
  B(x)->file=fp;
  return x;
}
BUILTIN(tmpname) {
  char name[]="/tmp/leng-XXXXXX";
  int fd=mkstemp(name);
  if (fd<0) fail("cannot create temporary file");
  close(fd);
  return one(text(name));
}
BUILTIN(unlink) { return one(remove(cstr(A(0))) ? NIL : YES); }
BUILTIN(open) {
  W x=openfile(A(0),A(1)?cstr(a[1]):"r");
  return x ? one(x) : two(NIL,text("cannot open file"));
}
BUILTIN(close) {
  FILE *fp=handle(A(0));
  B(a[0])->file=NULL;
  return one(fclose(fp)==0 ? YES : NIL);
}
BUILTIN(write) {
  FILE *fp=handle(A(0));
  for (W i=1;i<n;i++) {
    if (IS(a[i],FLOAT)) {
      if (fprintf(fp,"%.14g",B(a[i])->f)<0) return one(NIL);
      continue;
    }
    Str *s=S(strval(a[i]));
    if (fwrite(s->data,1,s->len,fp)!=s->len) return one(NIL);
  }
  return one(a[0]);
}
BUILTIN(seek) {
  FILE *fp=handle(A(0));
  const char *s=A(1)?cstr(a[1]):"cur";
  int whence=!strcmp(s,"set")?SEEK_SET:!strcmp(s,"end")?SEEK_END:SEEK_CUR;
  if (fseek(fp,A(2)?asint(a[2]):0,whence)) return one(NIL);
  return one(integer(ftell(fp)));
}
static W readpart(FILE *fp,W format) {
  if (tag(format)==INT) {
    W size=asint(format);
    if (size<0 || size>INT_MAX) fail("invalid read size");
    if (!size) {
      int c=getc(fp);
      if (c==EOF) return NIL;
      ungetc(c,fp);
      return newstr(0);
    }
    W v=newstr(size);
    S(v)->len=fread(S(v)->data,1,size,fp);
    return S(v)->len ? v : NIL;
  }
  const char *s=format ? cstr(format) : "l";
  if (*s=='*') s++;
  if (*s=='n') {
    char token[256];
    if (fscanf(fp," %255[0-9eE.+-]",token)!=1) return NIL;
    char *end;
    W value=strtoll(token,&end,10);
    if (!*end) return integer(value);
    double d=strtod(token,&end);
    return *end ? NIL : real(d);
  }
  if (*s=='a') {
    Buffer b={0};
    char buf[8192];
    size_t r;
    while ((r=fread(buf,1,sizeof buf,fp))) append(&b,buf,r);
    return built(&b);
  }
  if (*s!='l' && *s!='L') fail("invalid read format");
  char *line=NULL;
  size_t cap=0;
  ssize_t len=getline(&line,&cap,fp);
  if (len>0 && *s=='l' && line[len-1]=='\n') len--;
  W v=len<0 ? NIL : bytes(line,len);
  free(line);
  return v;
}
BUILTIN(read) {
  FILE *fp=handle(A(0));
  if (n<=1) return one(readpart(fp,0));
  nr=0;
  for (W i=1;i<n;i++) {
    W v=readpart(fp,a[i]);
    results[nr++]=v;
    if (!v) break;
  }
  return results[0];
}
BUILTIN(lineIter) {
  W f=env(self,0);
  W value=readpart(handle(f),env(self,1));
  if (!value && env(self,2)) d_close(0,1,&f);
  return one(value);
}
BUILTIN(lines) {
  int owned=!IS(A(0),FILEOBJ);
  W f=owned ? openfile(A(0),"r") : a[0];
  if (!f) fail("cannot open file");
  W iter=closure(d_lineIter,3);
  capture(iter,0,f);
  capture(iter,1,A(1));
  capture(iter,2,owned?YES:NIL);
  return one(iter);
}
