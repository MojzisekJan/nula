/* Private, translation-unit local operations for the tagged Leng ABI.
 * Values are nil, booleans, small integers, or aligned heap pointers.
 * The low bit tags integers. Overflowing that representation boxes the
 * original 64 bits. No pointer relies on floating point NaN payloads. */
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <limits.h>
#include <errno.h>
#include <ctype.h>
#include <setjmp.h>
#include <unistd.h>

typedef NI64 W;
typedef W (*Body)(W, W, W *);
enum { NIL = 0, NO = 2, YES = 6 };
enum { INT, FLOAT, STR, TABLE, FN, CELL, FILEOBJ, THREAD, ITER, SCRATCH };
typedef struct Obj Obj;
typedef struct { W k, v; } Entry;
struct Obj {
  Obj *next;
  int type, marked;
  size_t bytes;
};
typedef struct { Obj h; size_t len; unsigned hash, room; char data[]; } Str;
typedef struct {
  Obj h;
  W meta, *array;
  size_t capacity, length, size, used;
  Entry *map;
  /* Small records and short lists avoid a second allocation. */
  union { Entry small[8]; W items[4]; };
  W index;
} Table;
typedef struct { Obj h; Body fn; int n, direct; W env[]; } Closure;
typedef struct { Obj h; union { W i; double f; FILE *file; }; } Box;
typedef struct { Obj h; W a,b,pos,extra; } Iter;
typedef struct Trap { struct Trap *outer; jmp_buf jump; } Trap;
static Trap *trap;
static W thrown;
static Obj *heap;
static size_t allocated, limit = 4194304;
static W library, methods, filemethods;
static W *constants;
static W nconstants;
#define PTR(t,x) ((t *)(intptr_t)(x))
#define V(x) ((W)(intptr_t)(x))
#define OBJ(x) PTR(Obj,x)
#define T(x) PTR(Table,x)
#define S(x) PTR(Str,x)
#define F(x) PTR(Closure,x)
#define B(x) PTR(Box,x)
#define IT(x) PTR(Iter,x)
#define IS(x,t) (isptr(x) && OBJ(x)->type == (t))
#define BOOL(x) ((x) ? YES : NO)
#define BUILTIN(name) static W d_##name(W self, W n, W *a)
static int isptr(W x) { return x && !(x & 7); }
static W truth(W x) { return x != NIL && x != NO; }
static W tag(W x) { return (x & 1) ? INT : isptr(x) ? OBJ(x)->type : -1; }
static void *checked(void *p) {
  if (!p) { fputs("out of memory\n", stderr); exit(1); }
  return p;
}
/* Short lived values use segregated free lists. Each block remains
 * individually visible to the collector. No object moves. */
enum { NCLASS=21, PAGE=65536, LARGE=8192 };
static size_t sizeClass(size_t size) {
  if (size<=256) return (size+15)/16;
  return 16+(32-__builtin_clz((unsigned)size-1))-8;
}
typedef struct Page {
  struct Page *prev;
  unsigned char data[];
} Page;
static Page *pages;
static size_t available;
static Obj *bins[NCLASS+1];
static Obj *acquire(size_t size) {
  if (size>LARGE) return checked(calloc(1,size));
  size_t bin=sizeClass(size);
  Obj *p=bins[bin];
  if (p) {
    bins[bin]=p->next;
    memset(p,0,size);
    return p;
  }
  size_t unit=bin<=16 ? bin*16 : (size_t)1<<(bin-8);
  if (available<unit) {
    Page *page=checked(calloc(1,sizeof(Page)+PAGE));
    page->prev=pages;
    pages=page;
    available=PAGE;
  }
  available-=unit;
  return (Obj *)(pages->data+available);
}
static void recycle(Obj *o) {
  size_t size=o->type==TABLE ? sizeof(Table) : o->bytes;
  if (size>LARGE) { free(o); return; }
  size_t bin=sizeClass(size);
  o->next=bins[bin];
  bins[bin]=o;
}
static W allocobj(int type, size_t size) {
  Obj *p = acquire(size);
  p->next = heap;
  heap = p;
  p->type = type;
  p->bytes = size;
  allocated += size;
  return V(p);
}
static W box(int type, W bits) {
  W p = allocobj(type,sizeof(Box));
  B(p)->i = bits;
  return p;
}
static W integer(W i) {
  if (i < LLONG_MIN/2 || i > LLONG_MAX/2) return box(INT,i);
  return (W)(((uint64_t)i << 1) | 1);
}
static W unbox(W v) { return (v & 1) ? v >> 1 : B(v)->i; }
static W real(double d) {
  W p = box(FLOAT,0);
  B(p)->f = d;
  return p;
}
static W newstr(size_t len) {
  if (len > INT_MAX) exit(1);
  W p = allocobj(STR,sizeof(Str)+len+1);
  S(p)->len = len;
  return p;
}
static W bytes(const char *s, size_t len) {
  W p = newstr(len);
  if (len) memcpy(S(p)->data,s,len);
  return p;
}
static W text(const char *s) { return bytes(s,strlen(s)); }
static _Noreturn void raiseval(W x) {
  thrown = x;
  if (trap) longjmp(trap->jump,1);
  fprintf(stderr,"%s\n",IS(x,STR) ? S(x)->data : "unhandled error");
  exit(1);
}
static _Noreturn void fail(const char *s) { raiseval(text(s)); }
static W asint(W x) {
  if (tag(x) == INT) return unbox(x);
  if (IS(x,FLOAT)) {
    double d = B(x)->f;
    if (d >= -0x1p63 && d < 0x1p63 && d == (W)d) return (W)d;
  }
  fail("integer expected");
}
static double number(W x) {
  if (tag(x)==INT) return (double)unbox(x);
  if (IS(x,FLOAT)) return B(x)->f;
  if (IS(x,STR)) {
    char *end;
    double d = strtod(S(x)->data,&end);
    if (end != S(x)->data && !*end) return d;
  }
  fail("number expected");
}
static const char *typenameof(W x) {
  if (x==NIL) return "nil";
  switch (tag(x)) {
    case INT: case FLOAT: return "number";
    case STR: return "string";
    case TABLE: return "table";
    case FN: return "function";
    case THREAD: return "thread";
    case FILEOBJ: return "userdata";
    default: return "boolean";
  }
}
static const char *decimal(W i,char *buf,size_t *len) {
  uint64_t v=i<0 ? 0-(uint64_t)i : (uint64_t)i;
  char *end=buf+32, *p=end;
  do { *--p='0'+v%10; v/=10; } while (v);
  if (i<0) *--p='-';
  *len=end-p;
  return p;
}
static W stringify(W x) {
  if (IS(x,STR)) return x;
  char buf[64];
  if (tag(x)==INT) {
    size_t n;
    const char *p=decimal(unbox(x),buf,&n);
    return bytes(p,n);
  }
  else if (IS(x,FLOAT)) {
    snprintf(buf,sizeof buf,"%.14g",B(x)->f);
    if (!buf[strspn(buf,"-0123456789")]) strcat(buf,".0");
  } else if (x==YES || x==NO || x==NIL) return text(!x ? "nil" : x==YES ? "true" : "false");
  else fail("unsupported conversion to string");
  return text(buf);
}
static W strval(W x) {
  if (tag(x)==STR || tag(x)==INT || tag(x)==FLOAT) return stringify(x);
  fail("string expected");
}
static const char *cstr(W x) { return S(strval(x))->data; }
static const char *part(W x,char *buf,size_t *len) {
  if (tag(x)==INT) {
    return decimal(unbox(x),buf,len);
  }
  Str *s=S(strval(x));
  *len=s->len;
  return s->data;
}
static W cat(W a, W b) {
  char x[32],y[32];
  size_t m,n;
  const char *s=part(a,x,&m), *t=part(b,y,&n);
  W v=newstr(m+n);
  memcpy(S(v)->data,s,m);
  memcpy(S(v)->data+m,t,n);
  return v;
}

/* Results are consumed immediately or snapshotted by the caller. */
enum { MAXVALUES=65536 };
static W results[MAXVALUES], nr;
static W resultAt(W i) { return i<nr ? results[i] : NIL; }
static W one(W x) { nr=1; return results[0]=x; }
static W two(W x,W y) { nr=2; results[1]=y; return results[0]=x; }
static W none(void) { nr=0; return NIL; }
static W give(W count, W *args, W spread) {
  W extra=spread ? nr : 0;
  if (count+extra>MAXVALUES) fail("too many results");
  if (extra) memmove(results+count,results,extra*sizeof(W));
  if (count) memmove(results,args,count*sizeof(W));
  nr=count+extra;
  return resultAt(0);
}
static W arg(W i,W n,W *a) { return i<n ? a[i] : NIL; }
#define A(i) arg(i,n,a)
static W rest(W skip,W n,W *a) { return n>skip ? give(n-skip,a+skip,0) : none(); }
static W closure(Body body, int n) {
  W x=allocobj(FN,sizeof(Closure)+sizeof(W)*n);
  F(x)->fn=body;
  F(x)->n=n;
  return x;
}
static W capture(W x,W i,W cell) { return F(x)->env[i]=cell; }
static W env(W x,W i) { return F(x)->env[i]; }
static W cell(W x) { return box(CELL,x); }
static W getcell(W x) { return B(x)->i; }
static W setcell(W x,W value) { return B(x)->i=value; }

/* Dense positive keys and an open-addressed map share a table. */
static W table(void) { return allocobj(TABLE,sizeof(Table)); }
static int same(W a,W b) {
  if (a==b && !IS(a,FLOAT)) return 1;
  if (tag(a)==FLOAT || tag(b)==FLOAT) {
    if (tag(a)>FLOAT || tag(b)>FLOAT || tag(a)<0 || tag(b)<0) return 0;
    long double x=tag(a)==FLOAT ? (long double)B(a)->f : (long double)unbox(a);
    long double y=tag(b)==FLOAT ? (long double)B(b)->f : (long double)unbox(b);
    return x==y;
  }
  if (IS(a,STR) && IS(b,STR))
    return S(a)->len==S(b)->len && !memcmp(S(a)->data,S(b)->data,S(a)->len);
  return IS(a,INT) && IS(b,INT) && unbox(a)==unbox(b);
}
static W key(W k) {
  if (IS(k,FLOAT)) {
    double f=B(k)->f;
    if (f>=-0x1p63 && f<0x1p63 && f==(W)f) return integer((W)f);
    if (f!=f) fail("NaN key");
  }
  return k;
}
static unsigned hashstr(const char *s,size_t n) {
  unsigned h=2166136261u;
  for (size_t i=0;i<n;i++) h=(h^(unsigned char)s[i])*16777619u;
  return h;
}
static unsigned hashkey(W k) {
  if (IS(k,STR)) {
    if (!S(k)->hash) S(k)->hash=hashstr(S(k)->data,S(k)->len);
    return S(k)->hash;
  }
  uint64_t x=(IS(k,INT)||IS(k,FLOAT)) ? (uint64_t)B(k)->i : (uint64_t)k;
  return (unsigned)((x*11400714819323198485ull)>>32);
}
static Entry *slot(Table *t,W k) {
  size_t i=hashkey(k)&(t->size-1);
  while (t->map[i].k && t->map[i].k!=k && !same(t->map[i].k,k)) i=(i+1)&(t->size-1);
  return &t->map[i];
}
static void resizeMap(Table *t) {
  size_t old=t->size;
  Entry *prev=t->map;
  if (!old && !t->capacity) {
    t->size=8;
    t->map=t->small;
    return;
  }
  t->size=old ? old*2 : 8;
  t->map=checked(calloc(t->size,sizeof(Entry)));
  allocated+=(t->size-old)*sizeof(Entry);
  t->h.bytes+=(t->size-old)*sizeof(Entry);
  t->used=0;
  for (size_t i=0;i<old;i++) if (prev[i].v) {
    *slot(t,prev[i].k)=prev[i];
    t->used++;
  }
  if (prev!=t->small) free(prev);
}
static inline W raw(W x,W k) {
  Table *t=T(x);
  k=key(k);
  if (tag(k)==INT) {
    W i=unbox(k);
    if (i>0 && (size_t)i<=t->capacity) return t->array[i-1];
  }
  return t->size ? slot(t,k)->v : NIL;
}
static void grow(Table *t) {
  size_t old=t->capacity, cap=old ? old*2 : 4;
  if (!old && !t->size) {
    t->capacity=cap;
    t->array=t->items;
  } else if (t->array==t->items) {
    t->array=checked(malloc(cap*sizeof(W)));
    memcpy(t->array,t->items,old*sizeof(W));
  } else t->array=checked(realloc(t->array,cap*sizeof(W)));
  memset(t->array+old,0,(cap-old)*sizeof(W));
  allocated+=(cap-old)*sizeof(W);
  t->h.bytes+=(cap-old)*sizeof(W);
  t->capacity=cap;
  if (t->size) for (size_t i=old+1;i<=cap;i++) {
    Entry *e=slot(t,integer(i));
    t->array[i-1]=e->v;
    e->v=NIL;
  }
}
static int isIndex(W k) {
  return IS(k,STR) && S(k)->len==7 && !memcmp(S(k)->data,"__index",7);
}
static W putraw(W x,W k,W v) {
  if (!k || !IS(x,TABLE)) fail("invalid table assignment");
  Table *t=T(x);
  k=key(k);
  if (tag(k)==INT) {
    W i=unbox(k);
    if (i>0 && (size_t)i<=t->capacity+1) {
      if ((size_t)i>t->capacity) grow(t);
      t->array[i-1]=v;
      if (!v && (size_t)i<=t->length) t->length=i-1;
      while (t->length<t->capacity && t->array[t->length]) t->length++;
      return v;
    }
  }
  if (t->used*4>=t->size*3) resizeMap(t);
  if (isIndex(k)) t->index=v;
  Entry *e=slot(t,k);
  if (!e->k) { e->k=k; t->used++; }
  return e->v=v;
}
static W appendResults(W x,W start) {
  for (W i=0;i<nr;i++) putraw(x,integer(start+i),results[i]);
  return x;
}
static W lookup(W x,const char *name) {
  if (!x || !T(x)->size) return NIL;
  Table *t=T(x);
  size_t n=strlen(name), i=hashstr(name,n)&(t->size-1);
  while (t->map[i].k) {
    W k=t->map[i].k;
    if (IS(k,STR) && S(k)->len==n && !memcmp(S(k)->data,name,n)) return t->map[i].v;
    i=(i+1)&(t->size-1);
  }
  return NIL;
}
static W meta(W x,const char *name) {
  return IS(x,TABLE) ? lookup(T(x)->meta,name) : NIL;
}
static W generalCall(W fn,W count,W *args,W spread) {
  W method=0;
  if (!IS(fn,FN)) {
    method=meta(fn,"__call");
    if (!IS(method,FN)) fail("function expected");
  }

  W extra=spread ? nr : 0, offset=!!method;
  W total=count+extra+offset;
  if (total>MAXVALUES) fail("too many arguments");
  W tmp[total+1];
  tmp[0]=fn;
  if (count) memcpy(tmp+offset,args,count*sizeof(W));
  if (extra) memcpy(tmp+offset+count,results,extra*sizeof(W));
  if (method) fn=method;
  return F(fn)->fn(fn,total,tmp);
}
static inline __attribute__((always_inline)) W invoke(W fn,W count,W *args,W spread) {
  if (!spread && IS(fn,FN)) return F(fn)->fn(fn,count,args);
  return generalCall(fn,count,args,spread);
}
static W call2(W fn,W a,W b) { return invoke(fn,2,(W[]){a,b},0); }
static W slowGet(W x,W k) {
  if (IS(x,STR)) return raw(methods,k);
  if (IS(x,FILEOBJ)) return raw(filemethods,k);
  for (int i=0;i<128;i++) {
    if (!IS(x,TABLE)) fail("table expected");
    W v=raw(x,k);
    if (v || !T(x)->meta) return v;
    W fn=T(T(x)->meta)->index;
    if (!fn) return NIL;
    if (IS(fn,FN)) return call2(fn,x,k);
    x=fn;
  }
  fail("index chain too long");
}
static W slowPut(W x,W k,W v) {
  for (int i=0;i<128;i++) {
    if (!IS(x,TABLE)) fail("table expected");
    if (!T(x)->meta || raw(x,k)) return putraw(x,k,v);
    W fn=meta(x,"__newindex");
    if (!fn) return putraw(x,k,v);
    if (IS(fn,FN)) return invoke(fn,3,(W[]){x,k,v},0);
    x=fn;
  }
  fail("newindex chain too long");
}
/* Most accesses hit an existing array slot or the first hash probe.
 * Check those cases before entering metamethod resolution. */
#define FAST static inline __attribute__((always_inline))
FAST W get(W x,W k) {
  if (IS(x,TABLE)) {
    Table *t=T(x);
    if ((k&1) && (uint64_t)((k>>1)-1)<t->capacity) {
      W v=t->array[(k>>1)-1];
      if (v || !t->meta) return v;
    } else if (IS(k,STR) && t->size) {
      Entry *e=slot(t,k);
      if (e->v || !t->meta) return e->v;
    }
  }
  return slowGet(x,k);
}
FAST W put(W x,W k,W v) {
  if (IS(x,TABLE) && IS(k,STR) && T(x)->size && S(k)->hash && !isIndex(k)) {
    Entry *e=&T(x)->map[S(k)->hash&(T(x)->size-1)];
    if (e->v && (e->k==k || same(e->k,k))) return e->v=v;
  }
  return slowPut(x,k,v);
}
static W binaryMeta(W a,W b,const char *op) {
  W fn=meta(a,op);
  return fn ? fn : meta(b,op);
}
static W eq(W a,W b) {
  if (same(a,b)) return YES;
  if (IS(a,TABLE) && IS(b,TABLE)) {
    W fn=binaryMeta(a,b,"__eq");
    if (fn) return BOOL(truth(call2(fn,a,b)));
  }
  return NO;
}
static W lt(W a,W b) {
  if ((a & b & 1)) return BOOL(a<b);
  if (IS(a,STR) && IS(b,STR)) {
    size_t m=S(a)->len, n=S(b)->len;
    int c=memcmp(S(a)->data,S(b)->data,m<n?m:n);
    return BOOL(c<0 || (!c && m<n));
  }
  W fn=binaryMeta(a,b,"__lt");
  if (fn) return BOOL(truth(call2(fn,a,b)));
  long double x=tag(a)==INT ? (long double)unbox(a) : number(a);
  long double y=tag(b)==INT ? (long double)unbox(b) : number(b);
  return BOOL(x<y);
}
static W le(W a,W b) {
  W fn=binaryMeta(a,b,"__le");
  if (fn) return BOOL(truth(call2(fn,a,b)));
  if ((IS(a,FLOAT) && B(a)->f!=B(a)->f) || (IS(b,FLOAT) && B(b)->f!=B(b)->f)) return NO;
  return BOOL(!truth(lt(b,a)));
}
static W ne(W a,W b) { return BOOL(!truth(eq(a,b))); }
static W ge(W a,W b) { return le(b,a); }
static W gt(W a,W b) { return lt(b,a); }
/* Lua keeps the integer subtype when a string parses as an integer.
 * Do not interpret a leading zero as octal. */
static W numeric(W x) {
  if (!IS(x,STR)) return x;
  char *s=S(x)->data, *end;
  while (isspace((unsigned char)*s)) s++;
  char *p=s+(*s=='+' || *s=='-');
  int hex=p[0]=='0' && (p[1]=='x' || p[1]=='X');
  errno=0;
  W i=hex ? (W)strtoull(s,&end,16) : strtoll(s,&end,10);
  if (end!=s && !errno) {
    while (isspace((unsigned char)*end)) end++;
    if (end==S(x)->data+S(x)->len) return integer(i);
  }
  double f=strtod(s,&end);
  if (s==end) fail("number expected");
  while (isspace((unsigned char)*end)) end++;
  if (end!=S(x)->data+S(x)->len) fail("number expected");
  return real(f);
}
static W neg(W x) {
  W fn=meta(x,"__unm");
  if (fn) return call2(fn,x,x);
  x=numeric(x);
  return tag(x)==INT ? integer(-unbox(x)) : real(-number(x));
}
static W lnot(W x) { return BOOL(!truth(x)); }
static W length(W x) {
  if (IS(x,STR)) return integer(S(x)->len);
  W fn=meta(x,"__len");
  if (fn) return call2(fn,x,x);
  if (!IS(x,TABLE)) fail("length requires table or string");
  return integer(T(x)->length);
}
#define ARITH(name,op,method) FAST W name(W a,W b) { \
  if (a & b & 1) return integer((a>>1) op (b>>1)); \
  if (IS(a,STR) && !IS(b,TABLE)) a=numeric(a); \
  if (IS(b,STR) && !IS(a,TABLE)) b=numeric(b); \
  if (tag(a)==INT && tag(b)==INT) return integer(unbox(a) op unbox(b)); \
  W fn=binaryMeta(a,b,method); \
  if (fn) return call2(fn,a,b); \
  return real(number(a) op number(b)); }
ARITH(add,+,"__add")
ARITH(sub,-,"__sub")
ARITH(mul,*,"__mul")
static W divide(W a,W b) {
  W fn=binaryMeta(a,b,"__div");
  return fn ? call2(fn,a,b) : real(number(a)/number(b));
}
static W floordiv(W a,W b,int mod) {
  W fn=binaryMeta(a,b,mod ? "__mod" : "__idiv");
  if (fn) return call2(fn,a,b);
  W x=asint(a), y=asint(b);
  if (!y) fail("division by zero");
  if (y==-1) return integer(mod ? 0 : -x);
  W r=x%y;
  int adjust=r && ((r<0)!=(y<0));
  return integer(mod ? (adjust?r+y:r) : x/y-adjust);
}
FAST W modulo(W a,W b) {
  if ((a & b & 1) && a>=0 && b>1) return integer((a>>1)%(b>>1));
  return floordiv(a,b,1);
}
static W idiv(W a,W b) { return floordiv(a,b,0); }
static W concat(W a,W b) {
  W fn=binaryMeta(a,b,"__concat");
  return fn ? call2(fn,a,b) : cat(a,b);
}
BUILTIN(print) {
  for (W i=0;i<n;i++) {
    Str *s=S(stringify(a[i]));
    if (i) putchar('\t');
    fwrite(s->data,1,s->len,stdout);
  }
  putchar('\n');
  return none();
}
BUILTIN(type) { return one(text(typenameof(A(0)))); }
BUILTIN(tostring) { return one(stringify(A(0))); }
BUILTIN(setmetatable) {
  W x=A(0), m=A(1);
  if (!IS(x,TABLE) || (m && !IS(m,TABLE))) fail("table expected");
  T(x)->meta=m;
  return one(x);
}
BUILTIN(error) { raiseval(A(0)); }
BUILTIN(assert) {
  if (!truth(A(0))) raiseval(n>1 ? a[1] : text("assertion failed!"));
  return give(n,a,0);
}
static W protect(W n,W *a,int skip) {
  Trap frame={.outer=trap};
  trap=&frame;
  if (setjmp(frame.jump)) {
    trap=frame.outer;
    W error=thrown;
    if (skip==2) error=invoke(a[1],1,&error,0);
    return two(NO,error);
  }
  if (n<skip) fail("missing argument");
  invoke(a[0],n-skip,a+skip,0);
  trap=frame.outer;
  return give(1,(W[]){YES},1);
}
BUILTIN(pcall) { return protect(n,a,1); }
BUILTIN(xpcall) {
  if (n<2) fail("missing error handler");
  return protect(n,a,2);
}
BUILTIN(select) {
  W v=A(0);
  if (IS(v,STR) && S(v)->data[0]=='#') return one(integer(n-1));
  W i=asint(v);
  if (i<0) i+=n;
  if (i<1) fail("index out of range");
  return rest(i,n,a);
}
BUILTIN(max) {
  if (!n) fail("value expected");
  W v=a[0];
  for (W i=1;i<n;i++) if (truth(lt(v,a[i]))) v=a[i];
  return one(v);
}
static Table *tab(W x) {
  if (!IS(x,TABLE)) fail("table expected");
  return T(x);
}
BUILTIN(pack) {
  W t=table();
  for (W i=0;i<n;i++) putraw(t,integer(i+1),a[i]);
  putraw(t,text("n"),integer(n));
  return one(t);
}
BUILTIN(unpack) {
  W t=A(0);
  W i=A(1)?asint(a[1]):1, j=A(2)?asint(a[2]):(W)tab(t)->length;
  if (j<i) return none();
  if ((uint64_t)j-(uint64_t)i>=MAXVALUES) fail("too many results");
  W count=j-i+1;
  for (W p=0;p<count;p++) results[p]=get(t,integer(i+p));
  nr=count;
  return resultAt(0);
}
BUILTIN(insert) {
  W t=A(0), end=tab(t)->length+1, pos=n==2 ? end : asint(A(1));
  if ((n!=2 && n!=3) || pos<1 || pos>end) fail("invalid insertion");
  for (W i=end;i>pos;i--) putraw(t,integer(i),raw(t,integer(i-1)));
  putraw(t,integer(pos),a[n-1]);
  return none();
}
BUILTIN(remove) {
  W t=A(0), end=tab(t)->length, pos=A(1) ? asint(a[1]) : end;
  if (pos!=end && (pos<1 || pos>end+1)) fail("invalid removal");
  W value=raw(t,integer(pos));
  for (W i=pos;i<end;i++) putraw(t,integer(i),raw(t,integer(i+1)));
  putraw(t,integer(pos>end ? pos : end),NIL);
  return one(value);
}
BUILTIN(next) {
  Table *t=tab(A(0));
  W k=key(A(1));
  size_t array=0, map=0;
  if (k) {
    if (tag(k)==INT && unbox(k)>0 && (size_t)unbox(k)<=t->capacity) array=unbox(k);
    else {
      if (!t->size || !slot(t,k)->k) fail("invalid key to next");
      array=t->capacity;
      map=slot(t,k)-t->map+1;
    }
  }
  for (;array<t->capacity;array++) if (t->array[array]) return two(integer(array+1),t->array[array]);
  for (;map<t->size;map++) if (t->map[map].v) return two(t->map[map].k,t->map[map].v);
  return one(NIL);
}
BUILTIN(inext) {
  W k=integer(asint(A(1))+1), v=get(A(0),k);
  return v ? two(k,v) : one(NIL);
}
BUILTIN(pairs) {
  W x=A(0), fn=meta(x,"__pairs");
  if (fn) return invoke(fn,1,&x,0);
  return give(3,(W[]){closure(d_next,0),x,NIL},0);
}
BUILTIN(ipairs) {
  return give(3,(W[]){closure(d_inext,0),A(0),integer(0)},0);
}
static int compare(const void *p,const void *q,void *context) {
  W x=*(const W *)p,y=*(const W *)q, fn=V(context);
  if (truth(fn ? call2(fn,x,y) : lt(x,y))) return -1;
  return truth(fn ? call2(fn,y,x) : lt(y,x));
}
BUILTIN(sort) {
  Table *t=tab(A(0));
  W fn=A(1);
  if (fn && !IS(fn,FN)) fail("function expected");
  size_t len=t->length;
  if (len>1) {
    W tmp=allocobj(SCRATCH,sizeof(Box)+sizeof(W)*len);
    W *copy=(W *)(B(tmp)+1);
    memcpy(copy,t->array,len*sizeof(W));
    qsort_r(copy,len,sizeof(W),compare,PTR(void,fn));
    memcpy(t->array,copy,len*sizeof(W));
  }
  return none();
}
