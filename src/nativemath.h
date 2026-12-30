/* Numeric conversions and operations for the tagged Leng ABI. */
#include <math.h>
#include <time.h>
#include <locale.h>

static int numericDigit(unsigned char c) {
  if (c>='0' && c<='9') return c-'0';
  if (c>='A' && c<='Z') return c-'A'+10;
  if (c>='a' && c<='z') return c-'a'+10;
  return 36;
}

/* In explicit bases, including base 10, accumulation wraps modulo 2^64.
 * In default mode only hexadecimal integers wrap. Overflowing decimal
 * integers are retried as doubles. Compare with the actual byte length
 * so that a zero byte cannot terminate a numeral early. */
static W parseDigits(Str *s,int base) {
  const char *p=s->data, *end=p+s->len;
  while (p<end && isspace((unsigned char)*p)) p++;
  const char *start=p;
  int negative=(*p=='-');
  if (negative || *p=='+') p++;
  int explicitBase=base!=0, decimal=0;
  if (!base) {
    if (*p=='0' && (p[1]=='x' || p[1]=='X')) {
      base=16;
      p+=2;
    } else {
      decimal=1;
      base=10;
    }
  }
  const char *digits=p;
  uint64_t value=0;
  int overflow=0;
  while (p<end) {
    int digit=numericDigit(*p);
    if (digit>=base) break;
    if (decimal && value>((uint64_t)LLONG_MAX+negative-digit)/10) overflow=1;
    value=value*base+digit;
    p++;
  }
  int valid=p!=digits;
  while (p<end && isspace((unsigned char)*p)) p++;
  if (valid && p==end && !overflow) return integer((W)(negative ? 0-value : value));
  if (explicitBase) return NIL;

  /* Lua's numeric grammar excludes infinity and NaN spellings. */
  if (decimal && !isdigit((unsigned char)*digits) && *digits!='.' && *digits!=',') return NIL;
  char *after;
  double d=strtod(start,&after);
  if (after!=start) {
    while (after<end && isspace((unsigned char)*after)) after++;
    if (after==end) return real(d);
  }
  /* Like Lua, also accept a decimal dot under comma locales. Retry only
   * bounded inputs, without modifying an interned string or the locale. */
  if (s->len>200 || localeconv()->decimal_point[0]=='.') return NIL;
  const char *point=memchr(start,'.',end-start);
  if (!point) return NIL;
  char copy[201];
  memcpy(copy,start,end-start+1);
  copy[point-start]=localeconv()->decimal_point[0];
  d=strtod(copy,&after);
  if (after==copy) return NIL;
  while (isspace((unsigned char)*after)) after++;
  return after-copy==end-start ? real(d) : NIL;
}

static W parseNumber(W x) {
  if (IS(x,STR)) return parseDigits(S(x),0);
  return tag(x)==INT || tag(x)==FLOAT ? x : NIL;
}

static W exactInteger(W x) {
  if (tag(x)==INT) return x;
  if (IS(x,FLOAT)) {
    double d=B(x)->f;
    if (d>=-0x1p63 && d<0x1p63 && d==(W)d) return integer((W)d);
  }
  return NIL;
}

/* Shared with the string, packing and UTF-8 helpers. Argument numbers
 * are one-based as in Lua's diagnostics. */
static W needNumber(const char *name,int pos,W n,W *a) {
  W v=parseNumber(A(pos-1));
  if (!v) expected(name,pos,"number",n,a);
  return v;
}
static W needInteger(const char *name,int pos,W n,W *a) {
  W i=exactInteger(needNumber(name,pos,n,a));
  if (!i) badarg(name,pos,"number has no integer representation");
  return unbox(i);
}

BUILTIN(tonumber) {
  if (!n) badarg("tonumber",1,"value expected");
  if (!A(1)) return one(parseNumber(a[0]));
  W base=needInteger("tonumber",2,n,a);
  if (!IS(a[0],STR)) expected("tonumber",1,"string",n,a);
  if (base<2 || base>36) badarg("tonumber",2,"base out of range");
  return one(parseDigits(S(a[0]),(int)base));
}

/* Arithmetic operators perform string coercion, bitwise operators do not. */
static W power(W a,W b) {
  if (!numericTag(a) || !numericTag(b)) {
    W fn=binaryMeta(a,b,"__pow");
    if (fn) return callMeta(fn,a,b,"__pow");
    checkOperands(a,b,NIL,0);
  }
  double base=number(a), exponent=number(b);
  return real(exponent==2.0 ? base*base : pow(base,exponent));
}
static W dynamicDivision(W a,W b,int mod) {
  if (!numericTag(a) || !numericTag(b)) {
    W fn=binaryMeta(a,b,mod ? "__mod" : "__idiv");
    if (fn) return callMeta(fn,a,b,mod ? "__mod" : "__idiv");
    checkOperands(a,b,NIL,0);
  }
  if (tag(a)==INT && tag(b)==INT) return floordiv(a,b,mod);
  double x=number(a), y=number(b);
  if (!mod) return real(floor(x/y));
  double r=fmod(x,y);
  if ((r>0 && y<0) || (r<0 && y>0)) r+=y;
  return real(r);
}
FAST W dynMod(W a,W b) {
  if ((a & b & 1) && a>=0 && b>1) return integer((a>>1)%(b>>1));
  return dynamicDivision(a,b,1);
}
FAST W dynIdiv(W a,W b) {
  if ((a & b & 1) && a>=0 && b>1) return integer((a>>1)/(b>>1));
  return dynamicDivision(a,b,0);
}
static W bitOperand(W x,W a,W b) {
  W i=exactInteger(x);
  if (i) return unbox(i);
  if (tag(a)!=INT && tag(a)!=FLOAT) typeFailure("perform bitwise operation on",a);
  if (tag(b)!=INT && tag(b)!=FLOAT) typeFailure("perform bitwise operation on",b);
  failAt("number has no integer representation");
}
static W bnot(W x) {
  if (x & 1) return ~x | 1;
  W fn=exactInteger(x) ? NIL : meta(x,"__bnot");
  return fn ? callMeta(fn,x,x,"__bnot") : integer(~bitOperand(x,x,x));
}
#define BITOP(name,op,method) static W name(W a,W b) { \
  if (a & b & 1) return (a op b) | 1; \
  W fn=exactInteger(a) && exactInteger(b) ? NIL : binaryMeta(a,b,method); \
  if (fn) return callMeta(fn,a,b,method); \
  return integer(bitOperand(a,a,b) op bitOperand(b,a,b)); }
BITOP(band,&,"__band")
BITOP(bor,|,"__bor")
BITOP(bxor,^,"__bxor")
#undef BITOP
static W shiftBits(W a,W b,int left) {
  uint64_t v;
  W count;
  if (a & b & 1) {
    v=(uint64_t)(a>>1);
    count=b>>1;
  } else {
    W fn=exactInteger(a) && exactInteger(b) ? NIL : binaryMeta(a,b,left?"__shl":"__shr");
    if (fn) return callMeta(fn,a,b,left?"__shl":"__shr");
    v=(uint64_t)bitOperand(a,a,b);
    count=bitOperand(b,a,b);
  }
  if (count<=-64 || count>=64) return integer(0);
  if (count<0) { count=-count; left=!left; }
  return integer((W)(left ? v<<count : v>>count));
}
static W shiftLeft(W a,W b) { return shiftBits(a,b,1); }
static W shiftRight(W a,W b) { return shiftBits(a,b,0); }

#define NUMARG(name,pos) number(needNumber("math." #name,pos,n,a))
#define INTARG(name,pos) needInteger("math." #name,pos,n,a)
#define UNARY_MATH(name) BUILTIN(math_##name) { return one(real(name(NUMARG(name,1)))); }
UNARY_MATH(acos)
UNARY_MATH(asin)
UNARY_MATH(cos)
UNARY_MATH(cosh)
UNARY_MATH(exp)
UNARY_MATH(log10)
UNARY_MATH(sin)
UNARY_MATH(sinh)
UNARY_MATH(sqrt)
UNARY_MATH(tan)
UNARY_MATH(tanh)
#undef UNARY_MATH

static W roundedNumber(double x) {
  return x>=-0x1p63 && x<0x1p63 ? integer((W)x) : real(x);
}
BUILTIN(math_abs) {
  if (tag(A(0))==INT) {
    W i=unbox(a[0]);
    return one(i<0 ? integer((W)(0-(uint64_t)i)) : a[0]);
  }
  return one(real(fabs(NUMARG(abs,1))));
}
BUILTIN(math_atan) {
  double y=NUMARG(atan,1);
  double x=A(1)?NUMARG(atan,2):1;
  return one(real(atan2(y,x)));
}
BUILTIN(math_floor) {
  return one(tag(A(0))==INT ? a[0] : roundedNumber(floor(NUMARG(floor,1))));
}
BUILTIN(math_ceil) {
  return one(tag(A(0))==INT ? a[0] : roundedNumber(ceil(NUMARG(ceil,1))));
}
BUILTIN(math_fmod) {
  if (tag(A(0))==INT && tag(A(1))==INT) {
    W d=unbox(a[1]);
    if (!d) badarg("math.fmod",2,"zero");
    return one(integer(d==-1?0:unbox(a[0])%d));
  }
  double d=NUMARG(fmod,2);
  return one(real(fmod(NUMARG(fmod,1),d)));
}
BUILTIN(math_modf) {
  if (tag(A(0))==INT) return two(a[0],real(0));
  double x=NUMARG(modf,1);
  double whole=trunc(x);
  return two(roundedNumber(whole),real(x==whole ? 0 : x-whole));
}
BUILTIN(math_frexp) {
  int exponent=0;
  double mantissa=frexp(NUMARG(frexp,1),&exponent);
  return two(real(mantissa),integer(exponent));
}
BUILTIN(math_ldexp) {
  double x=NUMARG(ldexp,1);
  return one(real(ldexp(x,(int)INTARG(ldexp,2))));
}
BUILTIN(math_log) {
  double x=NUMARG(log,1);
  if (!A(1)) return one(real(log(x)));
  double base=NUMARG(log,2);
  return one(real(base==2 ? log2(x) : base==10 ? log10(x) : log(x)/log(base)));
}
BUILTIN(math_pow) {
  double x=NUMARG(pow,1);
  return one(real(pow(x,NUMARG(pow,2))));
}
BUILTIN(math_rad) { return one(real(NUMARG(rad,1)*(M_PI/180.0))); }
BUILTIN(math_deg) { return one(real(NUMARG(deg,1)*(180.0/M_PI))); }
BUILTIN(math_type) {
  if (!n) badarg("math.type",1,"value expected");
  int kind=tag(a[0]);
  return one(kind==INT ? text("integer") : kind==FLOAT ? text("float") : NIL);
}
BUILTIN(math_tointeger) {
  if (!n) badarg("math.tointeger",1,"value expected");
  return one(exactInteger(parseNumber(a[0])));
}
BUILTIN(math_ult) {
  uint64_t x=INTARG(ult,1);
  return one(BOOL(x<(uint64_t)INTARG(ult,2)));
}
BUILTIN(math_min) {
  if (!n) badarg("math.min",1,"value expected");
  W v=a[0];
  for (W i=1;i<n;i++) if (truth(lt(a[i],v))) v=a[i];
  return one(v);
}
BUILTIN(math_max) {
  if (!n) badarg("math.max",1,"value expected");
  W v=a[0];
  for (W i=1;i<n;i++) if (truth(lt(v,a[i]))) v=a[i];
  return one(v);
}

/* Same xoshiro256** stream and interval projection as mathlib.nim. */
static uint64_t mathState[4];
static uint64_t rotWord(uint64_t x,int n) { return (x<<n) | (x>>(64-n)); }
static uint64_t nextRandom(void) {
  uint64_t *s=mathState;
  uint64_t result=rotWord(s[1]*5,7)*9;
  uint64_t carry=s[1]<<17;
  s[2]^=s[0];
  s[3]^=s[1];
  s[1]^=s[2];
  s[0]^=s[3];
  s[2]^=carry;
  s[3]=rotWord(s[3],45);
  return result;
}
static void seedMath(W a,W b) {
  mathState[0]=(uint64_t)a;
  mathState[1]=0xff;
  mathState[2]=(uint64_t)b;
  mathState[3]=0;
  for (int i=0;i<16;++i) nextRandom();
}
BUILTIN(math_randomseed) {
  W x=n ? INTARG(randomseed,1) : (W)time(NULL);
  W y=n ? (A(1)?INTARG(randomseed,2):0) : V(mathState);
  seedMath(x,y);
  return two(integer(x),integer(y));
}
BUILTIN(math_random) {
  uint64_t sample=nextRandom();
  if (!n) return one(real((sample>>11)*0x1p-53));
  if (n>2) failAt("wrong number of arguments");
  W lo=n==1 ? 1 : INTARG(random,1);
  W hi=INTARG(random,n);
  if (n==1 && !hi) return one(integer((W)sample));
  if (lo>hi) badarg("math.random",1,"interval is empty");
  uint64_t width=(uint64_t)hi-(uint64_t)lo;
  uint64_t mask=width;
  for (int i=1;i<64;i*=2) mask|=mask>>i;
  while ((sample&mask)>width) sample=nextRandom();
  return one(integer((W)((uint64_t)lo+(sample&mask))));
}
#undef NUMARG
#undef INTARG

static void installMath(W mathlib) {
  putraw(library,text("tonumber"),closure(d_tonumber,0));
  putraw(mathlib,text("pi"),real(M_PI));
  putraw(mathlib,text("huge"),real(HUGE_VAL));
  putraw(mathlib,text("maxinteger"),integer(LLONG_MAX));
  putraw(mathlib,text("mininteger"),integer(LLONG_MIN));
  seedMath((W)time(NULL),V(mathState));
#define MATH_FN(name) putraw(mathlib,text(#name),closure(d_math_##name,0))
  MATH_FN(abs);
  MATH_FN(acos);
  MATH_FN(asin);
  MATH_FN(atan);
  putraw(mathlib,text("atan2"),lookup(mathlib,"atan"));
  MATH_FN(ceil);
  MATH_FN(cos);
  MATH_FN(cosh);
  MATH_FN(deg);
  MATH_FN(exp);
  MATH_FN(floor);
  MATH_FN(fmod);
  MATH_FN(frexp);
  MATH_FN(ldexp);
  MATH_FN(log);
  MATH_FN(log10);
  MATH_FN(max);
  MATH_FN(min);
  MATH_FN(modf);
  MATH_FN(pow);
  MATH_FN(rad);
  MATH_FN(random);
  MATH_FN(randomseed);
  MATH_FN(sin);
  MATH_FN(sinh);
  MATH_FN(sqrt);
  MATH_FN(tan);
  MATH_FN(tanh);
  MATH_FN(tointeger);
  MATH_FN(type);
  MATH_FN(ult);
#undef MATH_FN
}

/* Numeric for controls use the same three traced fields as other iterators.
 * In integer mode pos stores unsigned remaining increments, allowing a full
 * signed range, even when the sole negative step is INT64_MIN. In floating
 * mode extra holds the limit. The current value is NIL after exhaustion. */
static W forNumber(W x,const char *part) {
  W v=parseNumber(x);
  if (!v) {
    char msg[256];
    snprintf(msg,sizeof msg,"bad 'for' %s (number expected, got %s)",part,objectName(x));
    failAt(msg);
  }
  return v;
}
/* The emitter only uses this when the start is strictly above
 * LLONG_MIN, so that clamping a too-small bound still skips the loop. */
static W positiveLimit(W value) {
  if (tag(value)==INT) return unbox(value);
  W limit=forNumber(value,"limit");
  if (tag(limit)==INT) return unbox(limit);
  double f=B(limit)->f;
  if (f>=-0x1p63 && f<0x1p63) return (W)floor(f);
  return f>0 ? LLONG_MAX : LLONG_MIN;
}
static W forStart(W start,W bound,W step) {
  if (tag(start)==INT && tag(step)==INT) {
    W first=unbox(start), delta=unbox(step);
    if (!delta) failAt("'for' step is zero");
    W limit=forNumber(bound,"limit"), last;
    if (tag(limit)==INT) last=unbox(limit);
    else {
      double f=B(limit)->f;
      if (f>=-0x1p63 && f<0x1p63) last=(W)(delta>0 ? floor(f) : ceil(f));
      else if (f>0) {
        if (delta<0) return NIL;
        last=LLONG_MAX;
      } else {
        if (delta>0) return NIL;
        last=LLONG_MIN;
      }
    }
    if (delta>0 ? first>last : first<last) return NIL;
    W state=allocobj(ITER,sizeof(Iter));
    Iter *it=IT(state);
    it->a=start;
    it->b=step;
    it->pos=(W)(delta>0 ?
      ((uint64_t)last-(uint64_t)first)/(uint64_t)delta :
      ((uint64_t)first-(uint64_t)last)/(0-(uint64_t)delta));
    return state;
  }
  double last=number(forNumber(bound,"limit"));
  double delta=number(forNumber(step,"step"));
  double first=number(forNumber(start,"initial value"));
  if (delta==0) failAt("'for' step is zero");
  if (delta>0 ? last<first : first<last) return NIL;
  W state=allocobj(ITER,sizeof(Iter));
  Iter *it=IT(state);
  it->a=real(first);
  it->b=real(delta);
  it->extra=real(last);
  return state;
}
static W forNext(W state) {
  if (!state) return NIL;
  Iter *it=IT(state);
  W value=it->a;
  if (!value) return NIL;
  if (!it->extra) {
    if (!it->pos) it->a=NIL;
    else {
      it->pos=(W)((uint64_t)it->pos-1);
      it->a=integer(unbox(value)+unbox(it->b));
    }
  } else {
    double delta=B(it->b)->f, last=B(it->extra)->f;
    double next=B(value)->f+delta;
    it->a=(delta>0 ? next<=last : next>=last) ? real(next) : NIL;
  }
  return value;
}
/* Strings with numbers calculate through the metamethods of strings. */
static int stringOperands(W n,W *a,W *x,W *y,const char *event) {
  *x=numericTag(A(0)) ? a[0] : IS(A(0),STR) ? parseNumber(a[0]) : NIL;
  *y=numericTag(A(1)) ? a[1] : IS(A(1),STR) ? parseNumber(a[1]) : NIL;
  if (*x && *y) return 1;
  /* The metamethod of the second operand has not been tried. */
  W fn=IS(A(1),STR) ? NIL : meta(A(1),event);
  if (!fn) {
    char msg[256];
    snprintf(msg,sizeof msg,"attempt to %s a '%s' with a '%s'",event+2,typenameof(A(0)),typenameof(A(1)));
    failAt(msg);
  }
  *x=callMeta(fn,A(0),A(1),event);
  return 0;
}
#define STRING_OPERATOR(name,op,event) BUILTIN(string_##name) { \
  W x, y; \
  return one(stringOperands(n,a,&x,&y,event) ? op(x,y) : x); }
STRING_OPERATOR(add,add,"__add")
STRING_OPERATOR(sub,sub,"__sub")
STRING_OPERATOR(mul,mul,"__mul")
STRING_OPERATOR(div,divide,"__div")
STRING_OPERATOR(pow,power,"__pow")
static W stringDivision(W n,W *a,int mod) {
  W x, y;
  if (!stringOperands(n,a,&x,&y,mod ? "__mod" : "__idiv")) return one(x);
  if (tag(x)==INT && tag(y)==INT && !unbox(y))
    fail(mod ? "attempt to perform 'n%0'" : "attempt to divide by zero");
  return one(dynamicDivision(x,y,mod));
}
BUILTIN(string_mod) { return stringDivision(n,a,1); }
BUILTIN(string_idiv) { return stringDivision(n,a,0); }
BUILTIN(string_unm) {
  W x, y;
  return one(stringOperands(n,a,&x,&y,"__unm") ? neg(x) : x);
}
static void member(W table,const char *name,Body fn);
static void installStringArithmetic(void) {
#define METHOD(name) member(stringMeta,"__" #name,d_string_##name)
  METHOD(add); METHOD(sub); METHOD(mul); METHOD(div); METHOD(pow); METHOD(mod); METHOD(idiv); METHOD(unm);
#undef METHOD
}
