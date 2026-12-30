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
#include <locale.h>
#include <sys/resource.h>
#ifdef __OPTIMIZE__
#define FAST static inline __attribute__((always_inline))
#else
#define FAST static inline
#endif
typedef NI64 W;
static W located(W value);
static const char *programName;
static W messageWithTrace(W value);
static _Noreturn void uncaught(W value);
static _Noreturn void failAt(const char *msg);
static _Noreturn void raiseval(W x);
static W runClosers(W depth,W error);
static W runClosersHandled(W depth,W error,W handler);
static W closeDepth, closeStack, sourceLine;
static const char *sourcePath;
static int nonYieldable;
/* Native callbacks and Lua-to-Lua calls have independent limits. The
 * latter consume register slots, not a platform-dependent byte count. */
enum { NATIVE_LIMIT=198, HANDLER_RESERVE=5000 };
static int nativeDepth;
static unsigned registerBase;
static int overflowed;
static W callKind, callName;
static W nextIterator, indexIterator, packN;
static uintptr_t stackBottom;
static void installStringArithmetic(void);
static W parseNumber(W x);
static W needInteger(const char *fn,int i,W n,W *a);
static _Noreturn void typeFailure(const char *op,W v);
static W meta(W x,const char *name);
static W stringMeta, fileMeta, fileMetaOverrides;
static W numberMeta, booleanMeta, nilMeta, functionMeta, threadMeta, lightMeta;
static int warningOn;
static void markExtra(void);
static void releaseFile(W v);
typedef W (*Body)(W, W, W *);
enum { NIL = 0, NO = 2, YES = 6 };
enum { INT, FLOAT, STR, TABLE, FN, CELL, FILEOBJ, THREAD, ITER, SCRATCH, FREE };
typedef struct Obj Obj;
typedef struct { W k, v; size_t next; } Entry;
struct Obj {
  Obj *next;
  int type, marked;
  size_t bytes;
};
typedef struct { Obj h; size_t len; unsigned hash, room; char data[]; } Str;
typedef struct {
  Obj h;
  W meta, *array;
  size_t capacity, length, size, freeIndex;
  Entry *map;
  /* Small records and short lists avoid a second allocation. */
  union {
    Entry small[4];
    struct { Entry reserved[2]; W items[4]; };
  };
  W index;
  uint64_t finalizer;
} Table;
typedef struct {
  Obj h;
  Body fn;
  int n, direct;
#ifdef NULA_DYNAMIC_LOAD
  struct CompiledUnit *owner;
#endif
  W env[];
} Closure;
#ifdef NULA_DYNAMIC_LOAD
static W deferredBody(W,W,W*);
static W d_numberChunk(W,W,W*);
static void materialize(W fn);
static void dropCompiled(W fn);
static void trimCompiled(void);
#endif
typedef struct { Obj h; union { W i; double f; FILE *file; }; } Box;
typedef struct { Obj h; W a,b,pos,extra; } Iter;
typedef struct TraceFrame {
  struct TraceFrame *previous;
  W fn, kind, name, line, count, *args;
  int tail;
  W nlocals, *locals, unwound;
  const char *path;
} TraceFrame;
static TraceFrame *traceTop;
static __attribute__((noinline)) W debugLocals(W count,W *slots) {
  if (traceTop) {
    traceTop->nlocals=count;
    traceTop->locals=slots;
  }
  return NIL;
}
/* `handler` is the message handler of xpcall. */
typedef struct Trap { struct Trap *outer; TraceFrame *trace; W handler; int preserve; jmp_buf jump; } Trap;
static void saveFailureTrace(Trap *target);
static Trap *trap;
static W thrown;
static Obj *heap;
static size_t allocated, limit = 524288;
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
  if (!p) {
    fprintf(stderr,"%s: not enough memory\n",programName ? programName : "lua");
    exit(1);
  }
  return p;
}
/* The message exists before the memory is gone. Its handler could need
 * more memory, so neither a handler nor a traceback runs for it. */
static W memoryMessage;
static int isMemoryMessage(W x) {
  /* Lua knows this error by its text, whoever raises it. */
  return IS(x,STR) && S(x)->len==S(memoryMessage)->len && !memcmp(S(x)->data,S(memoryMessage)->data,S(x)->len);
}
static __attribute__((cold)) _Noreturn void noMemory(void);
/* Short lived values use segregated free lists. Each block remains
 * individually visible to the collector. No object moves. */
enum { NCLASS=21, PAGE=65536, LARGE=8192 };
static size_t sizeClass(size_t size) {
  if (size<=256) return (size+15)/16;
  return 16+(32-__builtin_clz((unsigned)size-1))-8;
}
/* A page starts at a multiple of its size. A bit for each 16 bytes tells
 * where blocks start, so any address inside a block leads to its object. */
typedef struct Page { uint64_t starts[PAGE/16/64]; } Page;
/* Leave room for the header of malloc, so that pages can lie side by side. */
enum { PAGE_END=PAGE-64 };
static Page **pages;
static size_t npages, pageCapacity, sortedPages;
static size_t available;
static Obj *bins[NCLASS+1];
/* Large objects have their place in this list in front of them. */
typedef struct { size_t place, unused; } LargeHeader;
static Obj **large;
static size_t nlarge, largeCapacity;
static LargeHeader *largeHeader(Obj *o) { return (LargeHeader *)o-1; }
static __attribute__((noinline)) Obj *acquireLarge(size_t size) {
  LargeHeader *h=calloc(1,sizeof *h+size);
  if (!h) noMemory();
  if (nlarge==largeCapacity) {
    size_t capacity=largeCapacity ? largeCapacity*2 : 64;
    Obj **more=realloc(large,capacity*sizeof *large);
    if (!more) {
      free(h);
      noMemory();
    }
    large=more;
    largeCapacity=capacity;
  }
  h->place=nlarge;
  return large[nlarge++]=(Obj *)(h+1);
}
static __attribute__((noinline,cold)) void addPage(void) {
  if (npages==pageCapacity) {
    size_t capacity=pageCapacity ? pageCapacity*2 : 64;
    Page **more=realloc(pages,capacity*sizeof *pages);
    if (!more) noMemory();
    pages=more;
    pageCapacity=capacity;
  }
  void *page;
  if (posix_memalign(&page,PAGE,PAGE_END)) noMemory();
  memset(page,0,sizeof(Page));
  pages[npages++]=page;
  available=PAGE_END;
}
static Obj *acquire(size_t size) {
  if (size>LARGE) return acquireLarge(size);
  size_t bin=sizeClass(size);
  Obj *p=bins[bin];
  if (p) bins[bin]=p->next;
  else {
    static Page *page;
    size_t unit=bin<=16 ? bin*16 : (size_t)1<<(bin-8);
    if (available<unit+sizeof(Page)) {
      addPage();
      page=pages[npages-1];
    }
    available-=unit;
    page->starts[available/1024]|=UINT64_C(1)<<(available/16%64);
    p=(Obj *)((char *)page+available);
  }
  memset(p,0,size);
  return p;
}
static void recycle(Obj *o) {
  size_t size=o->type==TABLE ? sizeof(Table) : o->bytes;
  if (size>LARGE) {
    size_t place=largeHeader(o)->place;
    large[place]=large[--nlarge];
    largeHeader(large[place])->place=place;
    free(largeHeader(o));
    return;
  }
  size_t bin=sizeClass(size);
  o->type=FREE;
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
  if (len > INT_MAX) noMemory();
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
/* Without an initializer, which would also clear the large jump buffer. */
FAST void enterTrap(Trap *t,Trap *outer,TraceFrame *trace,int preserve) {
  t->outer=outer;
  t->trace=trace;
  t->handler=NIL;
  t->preserve=preserve;
  trap=t;
}
static _Noreturn void raiseval(W x) {
  thrown = x;
  if (trap) {
#ifdef NULA_TRACE_FRAMES
    if (trap->preserve && !overflowed) saveFailureTrace(trap);
#endif
    traceTop=trap->trace;
    longjmp(trap->jump,1);
  }
  uncaught(x);
}
static _Noreturn void noMemory(void) {
  if (trap) trap->preserve=0;
  raiseval(memoryMessage);
}
static _Noreturn void fail(const char *s) { raiseval(text(s)); }
static W asint(W x) {
  if (IS(x,STR)) x=parseNumber(x);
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
  if (IS(x,STR)) { W v=parseNumber(x); if (v) return number(v); }
  typeFailure("perform arithmetic on",x);
}
static const char *typenameof(W x) {
  if (x==NIL) return "nil";
  switch (tag(x)) {
    case INT: case FLOAT: return "number";
    case STR: return "string";
    case TABLE: return "table";
    case FN: return "function";
    case THREAD: return "thread";
    case FILEOBJ: case CELL: return "userdata";
    default: return "boolean";
  }
}
static const char *objectName(W x);
static _Noreturn void badarg(const char *fn,int index,const char *why) {
  char message[512];
  if (sourceLine && callKind) {
    fn=S(callName)->data;
    if (callKind==1 && --index==0) {
      snprintf(message,sizeof message,"calling '%s' on bad self (%s)",fn,why);
      failAt(message);
    }
  }
  snprintf(message,sizeof message,"bad argument #%d to '%s' (%s)",index,fn,why);
  failAt(message);
}
static _Noreturn void expected(const char *fn,int index,const char *type,W n,W *a) {
  char why[256];
  snprintf(why,sizeof why,"%s expected, got %s",type,index>n ? "no value" : objectName(a[index-1]));
  badarg(fn,index,why);
}
static const char *objectName(W x) {
  W name=meta(x,"__name");
  return IS(name,STR) ? S(name)->data : typenameof(x);
}
/* Expressions carry descriptions of their operands in a single literal.
 * Only error paths decode these NUL-separated suffixes. */
static const char *originAt(W origins,int pos) {
  if (!origins) return "";
  const char *s=S(origins)->data;
  for (int i=0;i<pos;i++) s+=strlen(s)+1;
#ifdef NULA_DYNAMIC_LOAD
  if (sourceLine<0) {
    if (!strncmp(s," (local '",9)) return "";
    if (!strncmp(s," (global '",10)) {
      static char field[512];
      snprintf(field,sizeof field," (field '%s",s+10);
      return field;
    }
  }
#endif
  return s;
}
static _Noreturn void operandError(const char *op,W value,W origins,int pos) {
  char msg[512];
  snprintf(msg,sizeof msg,"attempt to %s a %s value%s",op,objectName(value),originAt(origins,pos));
  failAt(msg);
}
static _Noreturn void typeFailure(const char *op,W v) {
  operandError(op,v,NIL,0);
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
    if (!buf[strspn(buf,"-0123456789")]) {
      size_t end=strlen(buf);
      buf[end]=localeconv()->decimal_point[0];
      buf[end+1]='0';
      buf[end+2]=0;
    }
  } else if (x==YES || x==NO || x==NIL) return text(!x ? "nil" : x==YES ? "true" : "false");
  else if (IS(x,FILEOBJ)) {
    if (!B(x)->file) return text("file (closed)");
    snprintf(buf,sizeof buf,"file (%p)",(void *)B(x)->file);
  }
  else snprintf(buf,sizeof buf,"%s: %p",objectName(x),PTR(void,x));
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
enum { MAXVALUES=1000000 };
/* Lua varargs remain live while a callee expands another result list.
 * The native result buffer is separate, so check the combined usage.
 * Native helpers forwarding the same arguments (pcall, resume) do not
 * own a second copy of the arguments on the Lua stack. */
static W valueSpace(TraceFrame *frame) {
  W available=MAXVALUES;
  for (;frame;frame=frame->previous)
    if (frame->locals) available-=frame->count;
  return available;
}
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

  }
  return k;
}
FAST unsigned hashstr(const char *s,size_t n) {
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
static size_t home(Table *t,W k) {
  if (tag(k)==INT) return (uint64_t)unbox(k)%((t->size-1)|1);
  if (k==YES || k==NO) return (k==YES)&(t->size-1);
  return hashkey(k)&(t->size-1);
}
static Entry *slot(Table *t,W k) {
  if (!t->size) return NULL;
  Entry *e=t->map+home(t,k);
  while (e->k!=k && !same(e->k,k)) {
    if (!e->next) return NULL;
    e=t->map+e->next-1;
  }
  return e;
}
/* As in tables.nim, displace a colliding entry if it belongs to another
 * chain. Retain deleted keys for next(), until their positions are reused. */
static Entry *newEntry(Table *t,W key) {
  if (!t->size) return NULL;
  size_t i=home(t,key);
  Entry *e=t->map+i;
  if (!e->v) return e;
  size_t j;
  do {
    if (!t->freeIndex) return NULL;
    j=--t->freeIndex;
  } while (t->map[j].k);
  Entry *freeSlot=t->map+j;
  size_t other=home(t,e->k);
  if (other!=i) {
    Entry *prev=t->map+other;
    while (prev->next!=i+1) prev=t->map+prev->next-1;
    prev->next=j+1;
    *freeSlot=*e;
    e->next=0;
    return e;
  }
  freeSlot->next=e->next;
  e->next=j+1;
  return freeSlot;
}
static inline W raw(W x,W k) {
  Table *t=T(x);
  k=key(k);
  if (tag(k)==INT) {
    W i=unbox(k);
    if (i>0 && (size_t)i<=t->capacity) {
      if ((size_t)i>t->length) t->length=i;
      return t->array[i-1];
    }
  }
  Entry *e=slot(t,k);
  return e ? e->v : NIL;
}
static void moveEntry(Table *t,W k,W v) {
  if (tag(k)==INT && unbox(k)>0 && (size_t)unbox(k)<=t->capacity)
    t->array[unbox(k)-1]=v;
  else {
    Entry *e=newEntry(t,k);
    e->k=k;
    e->v=v;
  }
}
/* Memory for both parts of a table, before anything of it changes. Small
 * parts have their place in the table. */
FAST void allocateParts(Table *t,size_t count,size_t hash,W **array,Entry **map) {
  *array=!count ? NULL : count<=4 ? t->items : calloc(count,sizeof(W));
  if (count && !*array) noMemory();
  *map=!hash ? NULL : (hash<=2 || (!count && hash<=4)) ? t->small : calloc(hash,sizeof(Entry));
  if (hash && !*map) {
    if (count>4) free(*array);
    noMemory();
  }
}
/* The split between the array and the hash, and the length hint,
 * determine which border # chooses in a sparse list. */
static void resizeParts(Table *t,size_t count,size_t fields) {
  size_t hash=fields ? 1 : 0;
  while (hash<fields) hash*=2;
  W *newArray;
  Entry *newMap;
  allocateParts(t,count,hash,&newArray,&newMap);
  Table old=*t;
  t->size=t->freeIndex=hash;
  t->length=t->capacity=count;
  t->array=newArray;
  if (t->array==t->items) memset(t->array,0,count*sizeof(W));
  t->map=newMap;
  if (t->map==t->small) memset(t->map,0,sizeof(t->small));
  allocated-=t->h.bytes;
  t->h.bytes=sizeof(Table)+(t->array==t->items ? 0 : count*sizeof(W))+
             (t->map==t->small ? 0 : t->size*sizeof(Entry));
  allocated+=t->h.bytes;
  W *array=old.array==t->items ? old.items : old.array;
  Entry *map=old.map==t->small ? old.small : old.map;
  size_t common=count<old.capacity ? count : old.capacity;
  if (common) memcpy(t->array,array,common*sizeof(W));
  for (size_t i=count;i<old.capacity;i++) if (array[i]) moveEntry(t,integer(i+1),array[i]);
  for (size_t i=0;i<old.size;i++) if (map[i].v) moveEntry(t,map[i].k,map[i].v);
  if (old.array!=t->items) free(old.array);
  if (old.map!=t->small) free(old.map);
}
/* Most constructor sizes are known before evaluating the fields.
 * Allocate once, including inline storage for short lists and records. */
FAST W sizedTable(W count,W fields) {
  W x=table();
  Table *t=T(x);
  size_t size=fields ? 1 : 0;
  while (size<(size_t)fields) size*=2;
  W *array;
  Entry *map;
  allocateParts(t,count,size,&array,&map);
  if (count) {
    t->capacity=t->length=count;
    t->array=array;
    if (count>4) t->h.bytes+=count*sizeof(W);
  }
  if (size) {
    t->size=t->freeIndex=size;
    t->map=map;
    if (map!=t->small) t->h.bytes+=size*sizeof(Entry);
  }
  allocated+=t->h.bytes-sizeof(Table);
  return x;
}
static int sliceOf(size_t index) {
  return index<=1 ? 0 : 64-__builtin_clzll(index-1);
}
static void rehash(Table *t,W extra) {
  size_t counts[32]={0}, total=0;
  for (size_t i=0;i<t->capacity;i++) if (t->array[i]) {
    counts[sliceOf(i+1)]++;
    total++;
  }
  for (size_t i=0;i<=t->size;i++) {
    if (i<t->size && !t->map[i].v) continue;
    W k=i<t->size ? t->map[i].k : extra;
    if (tag(k)==INT && unbox(k)>0 && unbox(k)<=INT_MAX) counts[sliceOf(unbox(k))]++;
    total++;
  }
  size_t cap=0, items=0, used=0;
  for (int i=0;i<32 && ((size_t)1<<i)/2<total;i++) {
    size_t n=(size_t)1<<i;
    used+=counts[i];
    if (used>n/2) { cap=n; items=used; }
  }
  resizeParts(t,cap,total-items);
}
static int isIndex(W k) {
  return IS(k,STR) && S(k)->len==7 && !memcmp(S(k)->data,"__index",7);
}
static W putrawSlow(W x,W k,W v) {
  if (!k) failAt("table index is nil");
  if (IS(k,FLOAT) && B(k)->f!=B(k)->f) failAt("table index is NaN");
  if (!IS(x,TABLE)) fail("invalid table assignment");
  Table *t=T(x);
  k=key(k);
  W index=tag(k)==INT ? unbox(k) : 0;
  if (index>0 && (size_t)index<=t->capacity) {
    if ((size_t)index>t->length) t->length=index;
    return t->array[index-1]=v;
  }
  if (isIndex(k)) t->index=v;
  Entry *e=slot(t,k);
  if (e) return e->v=v;
  if (!v) return NIL;
  e=newEntry(t,k);
  if (!e) {
    rehash(t,k);
    if (index>0 && (size_t)index<=t->capacity) return t->array[index-1]=v;
    e=newEntry(t,k);
  }
  e->k=k;
  return e->v=v;
}
/* Literal constructors already reserve the record slots. An empty
 * home bucket can be filled without searching a chain twice. */
FAST W putraw(W x,W k,W v) {
  if (IS(x,TABLE) && IS(k,STR) && T(x)->size && v) {
    unsigned h=S(k)->hash;
    if (!h) h=hashkey(k);
    Entry *e=T(x)->map+(h&(T(x)->size-1));
    if (!e->k || e->k==k) {
      if (isIndex(k)) T(x)->index=v;
      e->k=k;
      return e->v=v;
    }
  }
  return putrawSlow(x,k,v);
}
static W constructed(W x,W n) {
  Table *t=T(x);
  if (n<=0) return x;
  if ((size_t)n>t->capacity) {
    size_t fields=0;
    for (size_t i=0;i<t->size;i++) {
      W k=t->map[i].k;
      if (t->map[i].v && (tag(k)!=INT || unbox(k)<1 || unbox(k)>n)) fields++;
    }
    resizeParts(t,n,fields);
  } else if ((size_t)n<t->capacity) {
    for (size_t i=n;i<t->capacity;i++) if (t->array[i]) return x;
    t->capacity=t->length=n;
  }
  return x;
}
static W appendResults(W x,W start) {
  Table *t=T(x);
  W count=start+nr-1;
  if (!t->size && (size_t)count>=t->capacity) {
    if ((size_t)count>t->capacity) {
      if (count<=4) { t->array=t->items; t->capacity=count; }
      else resizeParts(t,count,0);
    }
    t->length=count;
    if (nr) memcpy(t->array+start-1,results,nr*sizeof(W));
    return x;
  }
  for (W i=0;i<nr;i++) putraw(x,integer(start+i),results[i]);
  return constructed(x,start+nr-1);
}
FAST W lookup(W x,const char *name) {
  if (!IS(x,TABLE) || !T(x)->size) return NIL;
  Table *t=T(x);
  size_t n=strlen(name), i=hashstr(name,n)&(t->size-1);
  while (t->map[i].k) {
    W k=t->map[i].k;
    if (IS(k,STR) && S(k)->len==n && !memcmp(S(k)->data,name,n)) return t->map[i].v;
    if (!t->map[i].next) return NIL;
    i=t->map[i].next-1;
  }
  return NIL;
}
static W valueMeta(W x) {
  switch (tag(x)) {
    case TABLE: return T(x)->meta;
    case STR: return stringMeta;
    case FILEOBJ: {
      W m=fileMetaOverrides ? raw(fileMetaOverrides,x) : NIL;
      return m==NO ? NIL : m ? m : fileMeta;
    }
    case INT: case FLOAT: return numberMeta;
    case FN: return functionMeta;
    case THREAD: return threadMeta;
    case CELL: return lightMeta;
    default: return x==NIL ? nilMeta : booleanMeta;
  }
}
FAST W meta(W x,const char *name) {
  return lookup(IS(x,TABLE)?T(x)->meta:valueMeta(x),name);
}
/* Keep enough space for reporting an error, even under pcall. The
 * bound follows stackful coroutines when they switch native stacks. */
enum { TAIL_CALL=10 };
static int hooksActive;
static void debugCall(W fn,W count,W *args,int returning);
static void debugLine(void);
static inline W hookedBody(W fn,W count,W *args,int tail) {
#ifdef NULA_DYNAMIC_LOAD
  if (__builtin_expect(F(fn)->fn==deferredBody || (hooksActive && F(fn)->fn==d_numberChunk),0)) materialize(fn);
#endif
#ifdef NULA_NO_HOOKS
  return F(fn)->fn(fn,count,args);
#else
  if (__builtin_expect(hooksActive,0)) debugCall(fn,count,args,tail?2:0);
  W value=F(fn)->fn(fn,count,args);
#ifdef NULA_TRACE_FRAMES
  /* The procedure's slot array no longer exists during a return hook. */
  traceTop->locals=NULL;
#endif
  if (__builtin_expect(hooksActive,0) && value!=TAIL_CALL) debugCall(fn,nr,results,1);
  return value;
#endif
}
static inline W enterBody(W fn,W count,W *args,int tail) {
#ifdef NULA_TRACE_FRAMES
  /* The linked list lives on the actual native stack. No allocation or
   * tracing is needed in units compiled without the debug library. */
  W line=sourceLine;
  const char *path=sourcePath;
  TraceFrame frame={traceTop,fn,callKind,callName,line,count,args,tail,0,NULL,NIL,path};
  if (traceTop) { traceTop->line=line; traceTop->path=path; }
  traceTop=&frame;
  W value=hookedBody(fn,count,args,tail);
  traceTop=frame.previous;
  if (value!=TAIL_CALL) {
    sourceLine=line;
    sourcePath=path;
  }
  return value;
#else
  return hookedBody(fn,count,args,tail);
#endif
}
static W forRemaining(W i,W high,W step) {
  uint64_t distance=step>0 ? (uint64_t)high-i : (uint64_t)i-high;
  uint64_t magnitude=step>0 ? (uint64_t)step : 0-(uint64_t)step;
  return integer((W)(distance/magnitude));
}
/* A line hook sees each round of a loop, also if it is on one line. */
static int jumpedBack;
static W jumpBack(W jumps) {
  jumpedBack=hooksActive && jumps;
  return NIL;
}
static W loopHook(W line) {
#ifndef NULA_NO_HOOKS
  if (__builtin_expect(hooksActive,0)) {
    if (sourceLine>=0) sourceLine=line;
    debugLine();
  }
#endif
  return NIL;
}
static W generalCall(W fn,W count,W *args,W spread,W kind,W name) {
  W extra=spread ? nr : 0;
  W initial=fn;
  int offset=0;
  while (!IS(fn,FN)) {
    W method=meta(fn,"__call");
    if (!method) {
#ifdef NULA_DYNAMIC_LOAD
      if (sourceLine<0 && kind==2) kind=0;
      if (sourceLine<0 && kind==5) kind=4;
#endif
      if (!kind) typeFailure("call",fn);
      static const char *role[]={"","method","local","upvalue","field","global","for iterator","metamethod","constant"};
      char msg[512];
      snprintf(msg,sizeof msg,"attempt to call a %s value (%s '%s')",objectName(fn),role[kind],S(name)->data);
      failAt(msg);
    }
    if (++offset>2000) failAt("'__call' chain too long");
    fn=method;
  }
  W total=count+extra+offset;
  if (spread && total>valueSpace(traceTop)) failAt("stack overflow");
  if (total>MAXVALUES) fail("too many arguments");
  W local[total<256 ? total+1 : 1];
  W *tmp=total<256 ? local : (W *)(OBJ(allocobj(SCRATCH,sizeof(Obj)+total*sizeof(W)))+1);
  for (int i=offset;i>0;i--) {
    tmp[i-1]=initial;
    if (i>1) initial=meta(initial,"__call");
  }
  if (count) memcpy(tmp+offset,args,count*sizeof(W));
  if (extra) memcpy(tmp+offset+count,results,extra*sizeof(W));
  return enterBody(fn,total,tmp,0);
}
/* A tail call returns a reserved tag to its nearest caller. The old
 * native frame is gone before we call the next function. Use the same
 * result buffer as return, including a final multivalue argument. */
static W tailTarget;
static int luaTarget(W fn);
static W tailCall(W fn,W count,W *args,W spread,W kind,W name) {
#ifdef NULA_TRACE_FRAMES
  /* A call to a C library function leaves its Lua caller visible. */
  if (IS(fn,FN) && !luaTarget(fn)) {
    callKind=kind;
    callName=name;
    return spread ? generalCall(fn,count,args,spread,kind,name) : enterBody(fn,count,args,0);
  }
#endif
  give(count,args,spread);
  tailTarget=fn;
  callKind=kind;
  callName=name;
  return TAIL_CALL;
}
FAST W pollHeap(void);
static __attribute__((noinline)) W dispatchTail(void) {
  W value;
  do {
    W count=nr,fn=tailTarget;
    W local[count<256 ? count+1 : 1];
    W *tmp=count<256 ? local : (W *)(OBJ(allocobj(SCRATCH,sizeof(Obj)+count*sizeof(W)))+1);
    if (count) memcpy(tmp,results,count*sizeof(W));
    pollHeap();
    value=IS(fn,FN) ? enterBody(fn,count,tmp,1) : generalCall(fn,count,tmp,0,callKind,callName);
  } while (value==TAIL_CALL);
  return value;
}
static _Noreturn void stackOverflow(void) {
  /* Do not materialize a traceback of up to a million frames while
   * handling exhaustion of the stack itself. */
  if (overflowed) fail("error in error handling");
  overflowed=1;
  failAt("stack overflow");
}
FAST W invokeAt(W fn,W count,W *args,W spread,W kind,W name,W slots) {
  callKind=kind;
  callName=name;
  unsigned base=registerBase;
#ifdef NULA_TRACE_FRAMES
  W line=sourceLine;
  const char *path=sourcePath;
#endif
  if (slots) registerBase=base+slots;
  if (__builtin_expect(registerBase>=MAXVALUES || (uintptr_t)__builtin_frame_address(0)<stackBottom,0))
    stackOverflow();
  W value=(!spread && IS(fn,FN)) ? enterBody(fn,count,args,0) : generalCall(fn,count,args,spread,kind,name);
  if (__builtin_expect(value==TAIL_CALL,0)) {
    value=dispatchTail();
#ifdef NULA_TRACE_FRAMES
    sourceLine=line;
    sourcePath=path;
#endif
  }
  if (slots) registerBase=base;
  return value;
}
FAST W invokeNamed(W fn,W count,W *args,W spread,W kind,W name) {
  return invokeAt(fn,count,args,spread,kind,name,0);
}
FAST W invoke(W fn,W count,W *args,W spread) {
  if (__builtin_expect(nativeDepth+nonYieldable>=NATIVE_LIMIT,0)) fail("C stack overflow");
  return invokeNamed(fn,count,args,spread,0,NIL);
}
static W call2(W fn,W a,W b) { return invoke(fn,2,(W[]){a,b},0); }
static W callMeta(W fn,W a,W b,const char *op) {
  if (!IS(fn,FN) && !meta(fn,"__call")) {
    char msg[256];
    snprintf(msg,sizeof msg,"attempt to call a %s value (metamethod '%s')",objectName(fn),op+2);
    failAt(msg);
  }
#ifdef NULA_TRACE_FRAMES
  return invokeNamed(fn,2,(W[]){a,b},0,7,text(op+2));
#else
  return invoke(fn,2,(W[]){a,b},0);
#endif
}
static W slowGet(W x,W k,W origins) {
  for (int i=0;i<2000;i++) {
    W m=valueMeta(x);
    if (IS(x,TABLE)) {
      W v=raw(x,k);
      if (v || !m) return v;
    }
    W fn=m ? T(m)->index : NIL;
    if (!fn) {
      if (IS(x,TABLE)) return NIL;
      operandError("index",x,i==0?origins:NIL,0);
    }
    if (IS(fn,FN)) return callMeta(fn,x,k,"__index");
    x=fn;
  }
  failAt("'__index' chain too long; possible loop");
}
static W slowPut(W x,W k,W v,W origins) {
  for (int i=0;i<2000;i++) {
    if (IS(x,TABLE) && (!T(x)->meta || raw(x,k))) return putraw(x,k,v);
    W fn=meta(x,"__newindex");
    if (!fn) {
      if (IS(x,TABLE)) return putraw(x,k,v);
      operandError("index",x,i==0?origins:NIL,0);
    }
    if (IS(fn,FN)) {
#ifdef NULA_TRACE_FRAMES
      return invokeNamed(fn,3,(W[]){x,k,v},0,7,text("newindex"));
#else
      return invoke(fn,3,(W[]){x,k,v},0);
#endif
    }
    x=fn;
  }
  failAt("'__newindex' chain too long; possible loop");
}
/* Most accesses hit an existing array slot or the first hash probe.
 * Check those cases before entering metamethod resolution. */
/* Literal keys are interned in native chunks. Most method and field
 * reads can compare the first key by identity and stay on this path
 * through a chain of table-valued __index entries. */
FAST Entry *fieldEntry(Table *t,W k,unsigned hash) {
  if (!t->size) return NULL;
  Entry *e=t->map+(hash&(t->size-1));
  for (;;) {
    W key=e->k;
    if (key==k) return e;
    if (IS(key,STR) && S(key)->hash==hash && S(key)->len==S(k)->len &&
        !memcmp(S(key)->data,S(k)->data,S(k)->len)) return e;
    if (!e->next) return NULL;
    e=t->map+e->next-1;
  }
}
FAST W getNamed(W x,W k,W origins) {
  if (IS(x,TABLE)) {
    Table *t=T(x);
    if ((k&1) && (uint64_t)((k>>1)-1)<t->capacity) {
      if ((size_t)(k>>1)>t->length) t->length=k>>1;
      W v=t->array[(k>>1)-1];
      if (v || !t->meta) return v;
    } else if (IS(k,STR)) {
      unsigned h=S(k)->hash;
      if (!h) h=hashkey(k);
      for (int i=0;i<2000;i++) {
        Entry *e=fieldEntry(t,k,h);
        if (e && e->v) return e->v;
        if (!t->meta) return NIL;
        W fn=T(t->meta)->index;
        if (!fn) return NIL;
        if (!IS(fn,TABLE)) break;
        t=T(fn);
      }
    }
  }
  return slowGet(x,k,origins);
}
FAST W get(W x,W k) { return getNamed(x,k,NIL); }
FAST W putNamed(W x,W k,W origins,W v) {
  if (IS(x,TABLE) && IS(k,STR) && S(k)->hash && !isIndex(k)) {
    Entry *e=fieldEntry(T(x),k,S(k)->hash);
    if (e && e->v) return e->v=v;
  }
  return slowPut(x,k,v,origins);
}
FAST W put(W x,W k,W v) { return putNamed(x,k,NIL,v); }
FAST W binaryMeta(W a,W b,const char *op) {
  W fn=meta(a,op);
  return fn ? fn : meta(b,op);
}
static W eq(W a,W b) {
  if (same(a,b)) return YES;
  if (IS(a,TABLE) && IS(b,TABLE)) {
    W fn=binaryMeta(a,b,"__eq");
    if (fn) return BOOL(truth(callMeta(fn,a,b,"__eq")));
  }
  return NO;
}
/* Metamethods never apply to two numbers, nor to two strings in an order. */
static int numericTag(W x) { return tag(x)==INT || tag(x)==FLOAT; }
static int comparable(W a,W b) {
  return (numericTag(a) && numericTag(b)) || (IS(a,STR) && IS(b,STR));
}
static W lt(W a,W b) {
  if ((a & b & 1)) return BOOL(a<b);
  if (IS(a,STR) && IS(b,STR)) {
    size_t m=S(a)->len, n=S(b)->len;
    int c=memcmp(S(a)->data,S(b)->data,m<n?m:n);
    return BOOL(c<0 || (!c && m<n));
  }
  W fn=comparable(a,b) ? NIL : binaryMeta(a,b,"__lt");
  if (fn) return BOOL(truth(callMeta(fn,a,b,"__lt")));
  if (tag(a)<INT || tag(a)>FLOAT || tag(b)<INT || tag(b)>FLOAT) {
    char msg[256];
    const char *first=objectName(a), *second=objectName(b);
    if (strcmp(first,second)) snprintf(msg,sizeof msg,"attempt to compare %s with %s",first,second);
    else snprintf(msg,sizeof msg,"attempt to compare two %s values",first);
    failAt(msg);
  }
  long double x=tag(a)==INT ? (long double)unbox(a) : number(a);
  long double y=tag(b)==INT ? (long double)unbox(b) : number(b);
  return BOOL(x<y);
}
static W le(W a,W b) {
  W fn=comparable(a,b) ? NIL : binaryMeta(a,b,"__le");
  if (fn) return BOOL(truth(callMeta(fn,a,b,"__le")));
  if ((IS(a,FLOAT) && B(a)->f!=B(a)->f) || (IS(b,FLOAT) && B(b)->f!=B(b)->f)) return NO;
  if ((tag(a)<INT || tag(a)>FLOAT || tag(b)<INT || tag(b)>FLOAT) &&
      !(IS(a,STR) && IS(b,STR)) && !binaryMeta(b,a,"__lt"))
    return lt(a,b); /* Preserve operand order in the diagnostic. */
  return BOOL(!truth(lt(b,a)));
}
static W ne(W a,W b) { return BOOL(!truth(eq(a,b))); }
static W ge(W a,W b) { return le(b,a); }
static W gt(W a,W b) { return lt(b,a); }
static W neg(W x) {
  if (!numericTag(x)) {
    W fn=meta(x,"__unm");
    if (fn) return callMeta(fn,x,x,"__unm");
    typeFailure("perform arithmetic on",x);
  }
  return tag(x)==INT ? integer(-unbox(x)) : real(-number(x));
}
static W lnot(W x) { return BOOL(!truth(x)); }
/* The boundary of a non-sequence can occur after an internal hole. */
static size_t border(Table *t,size_t lo,size_t hi) {
  while (hi-lo>1) {
    size_t mid=(lo+hi)/2;
    if (t->array[mid-1]) lo=mid; else hi=mid;
  }
  return lo;
}
static W rawLength(Table *t) {
  size_t n=t->capacity, hint=t->length;
  if (hint && !t->array[hint-1]) {
    size_t b=hint>1 && t->array[hint-2] ? hint-1 : border(t,0,hint);
    if (!(n&(n-1)) && b>n/2) t->length=b;
    return b;
  }
  if (hint<n) {
    if (!t->array[hint]) return hint;
    if (!t->array[n-1]) return t->length=border(t,hint,n);
  }
  if (!t->size || !raw(V(t),integer(n+1))) return n;
  W lo=n ? n : 1, hi=lo;
  while (hi<LLONG_MAX) {
    hi=hi>LLONG_MAX/2 ? LLONG_MAX : hi*2;
    if (!raw(V(t),integer(hi))) break;
    lo=hi;
  }
  while (hi-lo>1) {
    W mid=lo+(hi-lo)/2;
    if (raw(V(t),integer(mid))) lo=mid; else hi=mid;
  }
  return lo;
}
static W length(W x) {
  if (IS(x,STR)) return integer(S(x)->len);
  W fn=meta(x,"__len");
  if (fn) return callMeta(fn,x,x,"__len");
  if (!IS(x,TABLE)) typeFailure("get length of",x);
  return integer(rawLength(T(x)));
}
static _Noreturn void operandFailure(W a,W b,W origins,int bits);
/* The value of an operator whose operands are not both numbers, or for
 * the last five not both integers. Apart from the loops of a program,
 * and with the name of the event known to the C compiler. */
#define OPERATOR_META(op,event,bits) \
  static __attribute__((noinline)) W op##Meta(W a,W b,W origins) { \
    W fn=binaryMeta(a,b,event); \
    if (fn) return callMeta(fn,a,b,event); \
    operandFailure(a,b,origins,bits); }
OPERATOR_META(add,"__add",0)
OPERATOR_META(sub,"__sub",0)
OPERATOR_META(mul,"__mul",0)
OPERATOR_META(divide,"__div",0)
OPERATOR_META(dynMod,"__mod",0)
OPERATOR_META(dynIdiv,"__idiv",0)
OPERATOR_META(power,"__pow",0)
OPERATOR_META(band,"__band",1)
OPERATOR_META(bor,"__bor",1)
OPERATOR_META(bxor,"__bxor",1)
OPERATOR_META(shiftLeft,"__shl",1)
OPERATOR_META(shiftRight,"__shr",1)
#undef OPERATOR_META
#define ARITH(name,op) FAST W name(W a,W b) { \
  if (a & b & 1) return integer((a>>1) op (b>>1)); \
  if (!numericTag(a) || !numericTag(b)) return name##Meta(a,b,NIL); \
  if (tag(a)==INT && tag(b)==INT) return integer(unbox(a) op unbox(b)); \
  return real(number(a) op number(b)); }
ARITH(add,+)
ARITH(sub,-)
ARITH(mul,*)
static W divide(W a,W b) {
  if (!numericTag(a) || !numericTag(b)) return divideMeta(a,b,NIL);
  return real(number(a)/number(b));
}
static W floordiv(W a,W b,int mod) {
  W x=asint(a), y=asint(b);
  if (!y) failAt(mod ? "attempt to perform 'n%0'" : "attempt to divide by zero");
  if (y==-1) return integer(mod ? 0 : -x);
  W r=x%y;
  int adjust=r && ((r<0)!=(y<0));
  return integer(mod ? (adjust?r+y:r) : x/y-adjust);
}
static W concatAt(W a,W b,W origins,int pos) {
  int plain=(IS(a,STR) || numericTag(a)) && (IS(b,STR) || numericTag(b));
  W fn=plain ? NIL : binaryMeta(a,b,"__concat");
  if (fn) return callMeta(fn,a,b,"__concat");
  if (tag(a)<0 || tag(a)>STR) operandError("concatenate",a,origins,pos);
  if (tag(b)<0 || tag(b)>STR) operandError("concatenate",b,origins,pos+1);
  return cat(a,b);
}
static W concat(W a,W b) { return concatAt(a,b,NIL,0); }
static W concatNamed(W a,W b,W origins) { return concatAt(a,b,origins,0); }
static W catList(W n,W *items);
static W catListNamed(W n,W *items,W origins) {
  for (W i=0;i<n;i++) if (tag(items[i])<0 || tag(items[i])>STR) {
    W value=items[n-1], line=sourceLine;
    const char *path=sourcePath;
    for (W j=n-1;j>0;j--) {
      sourceLine=line;
      sourcePath=path;
      value=concatAt(items[j-1],value,origins,j-1);
    }
    return value;
  }
  return catList(n,items);
}
static W lengthNamed(W x,W origins) {
  if (!IS(x,TABLE) && !IS(x,STR) && !meta(x,"__len"))
    operandError("get length of",x,origins,0);
  return length(x);
}
static W exactInteger(W x);
static _Noreturn void operandFailure(W a,W b,W origins,int bits) {
  const char *op=bits ? "perform bitwise operation on" : "perform arithmetic on";
  if (!numericTag(a)) operandError(op,a,origins,0);
  if (!numericTag(b)) operandError(op,b,origins,1);
  char msg[512];
  snprintf(msg,sizeof msg,"number%s has no integer representation",originAt(origins,exactInteger(a)?1:0));
  failAt(msg);
}
static W power(W,W), band(W,W), bor(W,W), bxor(W,W), shiftLeft(W,W), shiftRight(W,W), bnot(W);
static inline W dynMod(W,W), dynIdiv(W,W);
#define NAMED_BINARY(op,bits) FAST W op##Named(W a,W b,W origins) { \
  if (!(a&b&1) && (bits ? !exactInteger(a) || !exactInteger(b) : !numericTag(a) || !numericTag(b))) \
    return op##Meta(a,b,origins); \
  return op(a,b); }
NAMED_BINARY(add,0)
NAMED_BINARY(sub,0)
NAMED_BINARY(mul,0)
NAMED_BINARY(divide,0)
NAMED_BINARY(dynMod,0)
NAMED_BINARY(dynIdiv,0)
NAMED_BINARY(power,0)
NAMED_BINARY(band,1)
NAMED_BINARY(bor,1)
NAMED_BINARY(bxor,1)
NAMED_BINARY(shiftLeft,1)
NAMED_BINARY(shiftRight,1)
#undef NAMED_BINARY
static W bnotNamed(W x,W origins) {
  if (!(x&1) && !exactInteger(x)) {
    W fn=meta(x,"__bnot");
    if (fn) return callMeta(fn,x,x,"__bnot");
    operandFailure(x,x,origins,1);
  }
  return bnot(x);
}
static W negNamed(W x,W origins) {
  if (!numericTag(x)) {
    W fn=meta(x,"__unm");
    if (fn) return callMeta(fn,x,x,"__unm");
    if (!IS(x,STR)) operandError("perform arithmetic on",x,origins,0);
  }
  return neg(x);
}
static W display(W x) {
  W fn=meta(x,"__tostring");
  if (!fn) return stringify(x);
  nonYieldable++;
  W v=invoke(fn,1,&x,0);
  nonYieldable--;
  if (tag(v)!=STR && tag(v)!=INT && tag(v)!=FLOAT)
    failAt("'__tostring' must return a string");
  return stringify(v);
}
BUILTIN(print) {
  for (W i=0;i<n;i++) {
    Str *s=S(display(a[i]));
    if (i) putchar('\t');
    fwrite(s->data,1,s->len,stdout);
  }
  putchar('\n');
  fflush(stdout);
  return none();
}
BUILTIN(type) {
  if (!n) badarg("type",1,"value expected");
  return one(text(typenameof(a[0])));
}
BUILTIN(tostring) {
  if (!n) badarg("tostring",1,"value expected");
  return one(display(a[0]));
}
static uint64_t nextFinalizer;
BUILTIN(setmetatable) {
  W x=A(0), m=A(1);
  if (!IS(x,TABLE)) expected("setmetatable",1,"table",n,a);
  if (n<2 || (m && !IS(m,TABLE))) expected("setmetatable",2,"nil or table",n,a);
  if (T(x)->meta && lookup(T(x)->meta,"__metatable")) failAt("cannot change a protected metatable");
  T(x)->meta=m;
  if (!T(x)->finalizer && lookup(m,"__gc")) T(x)->finalizer=++nextFinalizer;
  return one(x);
}
BUILTIN(getmetatable) {
  if (!n) badarg("getmetatable",1,"value expected");
  W x=a[0];
  W t=valueMeta(x);
  W protectedValue=lookup(t,"__metatable");
  return one(protectedValue ? protectedValue : t);
}
BUILTIN(rawget) {
  if (!IS(A(0),TABLE)) expected("rawget",1,"table",n,a);
  if (n<2) badarg("rawget",2,"value expected");
  return one(raw(a[0],a[1]));
}
BUILTIN(rawset) {
  if (!IS(A(0),TABLE)) expected("rawset",1,"table",n,a);
  if (n<3) badarg("rawset",3,"value expected");
  putraw(a[0],a[1],a[2]);
  return one(a[0]);
}
BUILTIN(rawequal) {
  if (n<2) badarg("rawequal",n+1,"value expected");
  return one(BOOL(same(a[0],a[1])));
}
BUILTIN(rawlen) {
  W x=A(0);
  if (IS(x,STR)) return one(integer(S(x)->len));
  if (IS(x,TABLE)) return one(integer(rawLength(T(x))));
  expected("rawlen",1,"table or string",n,a);
}
BUILTIN(warn) {
  if (!n) expected("warn",1,"string",n,a);
  for (W i=0;i<n;i++) if (tag(a[i])<INT || tag(a[i])>STR) expected("warn",i+1,"string",n,a);
  const char *s=cstr(a[0]);
  if (n==1 && *s=='@') {
    if (!strcmp(s,"@on")) warningOn=1;
    if (!strcmp(s,"@off")) warningOn=0;
  } else if (warningOn) {
    fputs("Lua warning: ",stderr);
    for (W i=0;i<n;i++) fputs(cstr(a[i]),stderr);
    putc('\n',stderr);
  }
  return none();
}
BUILTIN(error) {
  W why=A(0), level=A(1)?needInteger("error",2,n,a):1;
  if (IS(why,STR) && level>0) {
    if (level>1) {
      TraceFrame *frame=traceTop;
      while (frame && level-->0) frame=frame->previous;
      sourceLine=frame ? frame->line : 0;
      if (frame) sourcePath=frame->path;
    }
    if (sourceLine>0) why=located(why);
  }
  raiseval(why);
}
BUILTIN(assert) {
  if (!n) badarg("assert",1,"value expected");
  if (!truth(a[0])) {
    W why=n>1 ? a[1] : text("assertion failed!");
    raiseval(IS(why,STR) ? located(why) : why);
  }
  return give(n,a,0);
}
static W errorHandler(W fn,W error) {
  Trap frame;
  enterTrap(&frame,trap,traceTop,0);
  int locked=nonYieldable;
  unsigned base=registerBase;
  int depth=nativeDepth;
  volatile W message=error;
  W result;
  /* Lua calls the same message handler again if it raises another
   * error, until it succeeds or reaches the C-call limit. */
  for (volatile int tried=0;;tried++) {
    nonYieldable=locked+1;
    nativeDepth=depth+tried;
    registerBase=base;
    if (nativeDepth+nonYieldable>=NATIVE_LIMIT) {
      result=text("error in error handling");
      break;
    }
    if (!setjmp(frame.jump)) {
      W arg=message;
      result=invoke(fn,1,&arg,0);
      break;
    }
    message=thrown;
    if (isMemoryMessage(message)) {
      result=message;
      break;
    }
  }
  registerBase=base;
  nativeDepth=depth;
  nonYieldable=locked;
  trap=frame.outer;
  return result;
}
static W protectWithTrace(W n,W *a,int skip,int preserve) {
  Trap frame;
  W depth=closeDepth,line=sourceLine;
  const char *path=sourcePath;
  int locked=nonYieldable, previousOverflow=overflowed, nesting=nativeDepth;
  unsigned base=registerBase;
  enterTrap(&frame,trap,traceTop,preserve);
  if (skip==2) frame.handler=a[1];
  if (setjmp(frame.jump)) {
    trap=frame.outer;
    nonYieldable=locked;
    nativeDepth=nesting;
    registerBase=overflowed && !previousOverflow ? MAXVALUES-HANDLER_RESERVE : base;
    W error=skip==2 && !isMemoryMessage(thrown) ? errorHandler(a[1],thrown) : thrown;
    error=runClosersHandled(depth,error,skip==2 ? a[1] : NIL);
    overflowed=previousOverflow;
    registerBase=base;
    nativeDepth=nesting;
    nonYieldable=locked;
    sourceLine=line;
    sourcePath=path;
    return two(NO,error);
  }
  sourceLine=0;
  invoke(a[0],n-skip,a+skip,0);
  trap=frame.outer;
  sourceLine=line;
  sourcePath=path;
  return give(1,(W[]){YES},1);
}
static W protect(W n,W *a,int skip) {
  return protectWithTrace(n,a,skip,skip==2);
}
BUILTIN(pcall) {
  if (!n) badarg("pcall",1,"value expected");
  nativeDepth++;
  W v=protect(n,a,1);
  nativeDepth--;
  return v;
}
BUILTIN(xpcall) {
  if (!IS(A(1),FN)) expected("xpcall",2,"function",n,a);
  nativeDepth++;
  W v=protect(n,a,2);
  nativeDepth--;
  return v;
}
BUILTIN(select) {
  W v=A(0);
  if (IS(v,STR) && S(v)->data[0]=='#') return one(integer(n-1));
  W i=needInteger("select",1,n,a);
  if (i<0) i+=n;
  if (i<1) badarg("select",1,"index out of range");
  return rest(i,n,a);
}
BUILTIN(pack) {
  W t=sizedTable(n,1);
  if (n) memcpy(T(t)->array,a,n*sizeof(W));
  T(t)->map[0]=(Entry){packN,integer(n),0};
  return one(t);
}
static W tablength(W x) {
  W count=length(x);
  if (IS(count,STR)) count=parseNumber(count);
  if (tag(count)==INT) return unbox(count);
  if (IS(count,FLOAT)) {
    double d=B(count)->f;
    if (d>=-0x1p63 && d<0x1p63 && d==(W)d) return (W)d;
  }
  failAt("object length is not an integer");
}
BUILTIN(unpack) {
  W t=A(0);
  W i=A(1)?needInteger("table.unpack",2,n,a):1;
  W j=A(2)?needInteger("table.unpack",3,n,a):tablength(t);
  if (j<i) return none();
  if ((uint64_t)j-(uint64_t)i>=MAXVALUES) failAt("too many results to unpack");
  W count=j-i+1;
  if (IS(t,TABLE) && !T(t)->meta) {
    for (W p=0;p<count;p++) results[p]=raw(t,integer(i+p));
  } else {
    W block=allocobj(SCRATCH,sizeof(Obj)+count*sizeof(W));
    W *tmp=(W *)(OBJ(block)+1);
    for (W p=0;p<count;p++) tmp[p]=get(t,integer(i+p));
    memcpy(results,tmp,count*sizeof(W));
  }
  nr=count;
  return resultAt(0);
}
BUILTIN(insert) {
  W t=A(0);
  if (!IS(t,TABLE)) expected("table.insert",1,"table",n,a);
  W end=(W)((uint64_t)tablength(t)+1);
  if (n!=2 && n!=3) failAt("wrong number of arguments to 'insert'");
  W pos=n==2 ? end : needInteger("table.insert",2,n,a);
  if (n==3 && (pos<1 || pos>end)) badarg("table.insert",2,"position out of bounds");
  for (W i=end;i>pos;i--) put(t,integer(i),get(t,integer(i-1)));
  put(t,integer(pos),a[n-1]);
  return none();
}
BUILTIN(remove) {
  W t=A(0);
  if (!IS(t,TABLE)) expected("table.remove",1,"table",n,a);
  W end=tablength(t), pos=A(1) ? needInteger("table.remove",2,n,a) : end;
  if (pos!=end && (pos<1 || pos>end+1)) badarg("table.remove",2,"position out of bounds");
  W value=get(t,integer(pos));
  for (W i=pos;i<end;i++) put(t,integer(i),get(t,integer(i+1)));
  put(t,integer(pos>end ? pos : end),NIL);
  return one(value);
}
BUILTIN(move) {
  W src=A(0), from=needInteger("table.move",2,n,a);
  W last=needInteger("table.move",3,n,a), to=needInteger("table.move",4,n,a);
  W dst=A(4)?a[4]:src;
  if (!IS(src,TABLE)) expected("table.move",1,"table",n,a);
  if (!IS(dst,TABLE)) expected("table.move",5,"table",n,a);
  if (last<from) return one(dst);
  uint64_t span=(uint64_t)last-(uint64_t)from;
  if (span>=LLONG_MAX) badarg("table.move",3,"too many elements to move");
  if (to>LLONG_MAX-(W)span) badarg("table.move",4,"destination wrap around");
  int backward=to>from && to<=last && truth(eq(src,dst));
  for (W i=0;i<=(W)span;i++) {
    W k=backward ? (W)span-i : i;
    put(dst,integer(to+k),get(src,integer(from+k)));
  }
  return one(dst);
}
BUILTIN(next) {
  if (!IS(A(0),TABLE)) expected("next",1,"table",n,a);
  Table *t=T(a[0]);
  W k=key(A(1));
  size_t array=0, map=0;
  if (k) {
    if (tag(k)==INT && unbox(k)>0 && (size_t)unbox(k)<=t->capacity) array=unbox(k);
    else {
      Entry *e=slot(t,k);
      if (!e) failAt("invalid key to 'next'");
      array=t->capacity;
      map=e-t->map+1;
    }
  }
  for (;array<t->capacity;array++) if (t->array[array]) return two(integer(array+1),t->array[array]);
  for (;map<t->size;map++) if (t->map[map].v) return two(t->map[map].k,t->map[map].v);
  return one(NIL);
}
BUILTIN(inext) {
  W k=integer(needInteger("for iterator",2,n,a)+1), line=sourceLine;
  nonYieldable++;
  sourceLine=0;
  W v=get(A(0),k);
  sourceLine=line;
  nonYieldable--;
  return v ? two(k,v) : one(NIL);
}
BUILTIN(pairs) {
  if (!n) badarg("pairs",1,"value expected");
  W x=A(0), fn=meta(x,"__pairs");
  if (fn) {
    invoke(fn,1,&x,0);
    W k=resultAt(0), s=resultAt(1), v=resultAt(2);
    return give(3,(W[]){k,s,v},0);
  }
  return give(3,(W[]){nextIterator,x,NIL},0);
}
BUILTIN(ipairs) {
  if (!n) badarg("ipairs",1,"value expected");
  return give(3,(W[]){indexIterator,A(0),integer(0)},0);
}
/* Quicksort follows the order of reads, comparator calls and writes in
 * tablib.nim. A callback can change the table or trigger a metamethod. */
static int before(W fn,W x,W y) {
  return truth(fn ? call2(fn,x,y) : lt(x,y));
}
static void orderRange(W t,W fn,W lo,W hi,W seed) {
  while (lo<hi) {
    W a=get(t,integer(lo)), b=get(t,integer(hi));
    if (before(fn,b,a)) {
      put(t,integer(lo),b);
      put(t,integer(hi),a);
    }
    if (hi-lo==1) return;
    W q=(hi-lo)/4;
    W p=hi-lo<100 || !seed ? (hi+lo)/2 : lo+q+seed%(q*2);
    W mid=get(t,integer(p));
    a=get(t,integer(lo));
    if (before(fn,mid,a)) {
      put(t,integer(p),a);
      put(t,integer(lo),mid);
    } else {
      b=get(t,integer(hi));
      if (before(fn,b,mid)) {
        put(t,integer(p),b);
        put(t,integer(hi),mid);
      }
    }
    if (hi-lo==2) return;
    W pivot=get(t,integer(p));
    put(t,integer(p),get(t,integer(hi-1)));
    put(t,integer(hi-1),pivot);
    W i=lo, j=hi-1;
    for (;;) {
      a=get(t,integer(++i));
      while (before(fn,a,pivot)) {
        if (i==hi-1) failAt("invalid order function for sorting");
        a=get(t,integer(++i));
      }
      b=get(t,integer(--j));
      while (before(fn,pivot,b)) {
        if (j<i) failAt("invalid order function for sorting");
        b=get(t,integer(--j));
      }
      if (j<i) break;
      put(t,integer(i),b);
      put(t,integer(j),a);
    }
    put(t,integer(hi-1),a);
    put(t,integer(i),pivot);
    W smaller;
    if (i-lo<hi-i) {
      smaller=i-lo;
      orderRange(t,fn,lo,i-1,seed);
      lo=i+1;
    } else {
      smaller=hi-i;
      orderRange(t,fn,i+1,hi,seed);
      hi=i-1;
    }
    if ((hi-lo)/128>smaller) seed=(seed*25214903917LL+11)&0xfffffff;
  }
}
BUILTIN(sort) {
  W t=A(0), fn=A(1);
  if (!IS(t,TABLE)) expected("table.sort",1,"table",n,a);
  W count=tablength(t);
  if (count>1) {
    if (count>=INT_MAX) badarg("table.sort",1,"array too big");
    if (fn && !IS(fn,FN)) expected("table.sort",2,"function",n,a);
    nonYieldable++;
    orderRange(t,fn,1,count,0);
    nonYieldable--;
  }
  return none();
}
static W d_collectgarbage(W,W,W*);
static void installBase(W tablib) {
  struct rlimit bound;
  uintptr_t size=8*1024*1024;
  if (getrlimit(RLIMIT_STACK,&bound)==0 && bound.rlim_cur<size) size=bound.rlim_cur;
  stackBottom=(uintptr_t)__builtin_frame_address(0)-size+(size<262144?size/2:131072);
  packN=text("n");
  hashkey(packN);
  nextIterator=lookup(library,"next");
  indexIterator=closure(d_inext,0);
  stringMeta=table();
  putraw(stringMeta,text("__index"),methods);
  installStringArithmetic();
  fileMeta=table();
  putraw(fileMeta,text("__index"),filemethods);
  putraw(fileMeta,text("__name"),text("FILE*"));
  putraw(tablib,text("move"),closure(d_move,0));
#define BASE(name) putraw(library,text(#name),closure(d_##name,0))
  BASE(getmetatable);
  BASE(rawget);
  BASE(rawset);
  BASE(rawlen);
  BASE(rawequal);
  BASE(warn);
  BASE(collectgarbage);
#undef BASE
}
