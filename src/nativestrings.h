/* All strings carry their byte length, including embedded zeroes. */
/* Lua interns short strings. Only %p observes their identity, so avoid
 * interning on the allocation path. The collector prunes this private map. */
static W pointerStrings;
static W pointerIdentity(W v) {
  if (!IS(v,STR) || S(v)->len>40) return v;
  if (!pointerStrings) pointerStrings=table();
  W first=raw(pointerStrings,v);
  if (first) return first;
  putraw(pointerStrings,v,v);
  return v;
}
typedef struct { W value; size_t len, cap; } Buffer;
static void append(Buffer *b,const char *s,size_t n) {
  if (!n) return;
  if (n>INT_MAX-b->len) failAt("string too long");
  if (b->len+n>b->cap) {
    b->cap=2*(b->len+n)+32;
    if (b->cap>INT_MAX) b->cap=b->len+n;
    W next=newstr(b->cap);
    if (b->len) memcpy(S(next)->data,S(b->value)->data,b->len);
    b->value=next;
  }
  memcpy(S(b->value)->data+b->len,s,n);
  b->len+=n;
}
static void appendStr(Buffer *b,W v) {
  Str *s=S(strval(v));
  append(b,s->data,s->len);
}
static W built(Buffer *b) {
  if (!b->value) return newstr(0);
  S(b->value)->len=b->len;
  return b->value;
}
static W relative(W pos,W n) { return pos<0 ? n+pos+1 : pos; }
static W startAt(W i,W len) {
  W pos=relative(i,len);
  return pos<1 ? 0 : pos-1;
}
static W endAt(W i,W len) {
  W pos=relative(i,len);
  return pos>len ? len : pos;
}
#include <math.h>
static W needText(const char *fn,int i,W n,W *a) {
  W v=A(i-1);
  if (tag(v)!=STR && tag(v)!=INT && tag(v)!=FLOAT) expected(fn,i,"string",n,a);
  return strval(v);
}
BUILTIN(join) {
  W t=A(0);
  Table *array=IS(t,TABLE) ? T(t) : NULL;
  if (!array && (!meta(t,"__len") || !meta(t,"__index"))) expected("table.concat",1,"table",n,a);
  W last=tablength(t);
  W sep=A(1) ? needText("table.concat",2,n,a) : NIL;
  W i=A(2)?needInteger("table.concat",3,n,a):1, end=A(3)?needInteger("table.concat",4,n,a):last;
  if (array && !array->meta && i>=1 && end>=i && end<=(W)array->length) {
    /* The dense prefix has no holes. Reserve once when every element
     * is already a byte string. Decimal conversion uses stack scratch. */
    size_t bytes=0, gap=sep ? S(sep)->len : 0;
    W j=i;
    for (;j<=end;j++) {
      W v=array->array[j-1];
      if (!IS(v,STR)) break;
      bytes+=S(v)->len;
    }
    if (j>end) {
      W out=newstr(bytes+(end-i)*gap);
      char *p=S(out)->data;
      for (j=i;j<=end;j++) {
        if (gap && j!=i) { memcpy(p,S(sep)->data,gap); p+=gap; }
        Str *s=S(array->array[j-1]);
        memcpy(p,s->data,s->len);
        p+=s->len;
      }
      return one(out);
    }
  }
  Buffer b={0};
  for (W j=i;j<=end;j++) {
    if (sep && j!=i) appendStr(&b,sep);
    W v=get(t,integer(j));
    if (tag(v)!=STR && tag(v)!=INT && tag(v)!=FLOAT) {
      char err[128];
      snprintf(err,sizeof err,"invalid value (%s) at index %lld in table for 'concat'",typenameof(v),(long long)j);
      failAt(err);
    }
    char buf[32];
    size_t len;
    const char *data=part(v,buf,&len);
    append(&b,data,len);
    if (j==end) break;
  }
  return one(built(&b));
}
BUILTIN(rep) {
  Str *s=S(needText("string.rep",1,n,a));
  W count=needInteger("string.rep",2,n,a);
  Str *sep=A(2) ? S(needText("string.rep",3,n,a)) : NULL;
  size_t d=sep ? sep->len : 0;
  if (count<=0 || !(s->len+d)) return one(newstr(0));
  if ((uint64_t)count>INT_MAX/(s->len+d)) failAt("resulting string too large");
  W out=newstr(count*(s->len+d)-d);
  char *p=S(out)->data;
  for (W i=0;i<count;i++) {
    if (i && d) { memcpy(p,sep->data,d); p+=d; }
    memcpy(p,s->data,s->len);
    p+=s->len;
  }
  return one(out);
}
BUILTIN(sub) {
  Str *s=S(needText("string.sub",1,n,a));
  W i=startAt(needInteger("string.sub",2,n,a),s->len), j=endAt(A(2) ? needInteger("string.sub",3,n,a) : -1,s->len);
  return one(i>=j ? newstr(0) : bytes(s->data+i,j-i));
}
BUILTIN(byte) {
  Str *s=S(needText("string.byte",1,n,a));
  W first=A(1) ? needInteger("string.byte",2,n,a) : 1;
  W i=startAt(first,s->len), j=endAt(A(2) ? needInteger("string.byte",3,n,a) : first,s->len);
  if (j<=i) return none();
  if (j-i>MAXVALUES) failAt("too many results");
  nr=0;
  while (i<j) results[nr++]=integer((unsigned char)s->data[i++]);
  return results[0];
}
BUILTIN(char) {
  W s=newstr(n);
  for (W i=0;i<n;i++) {
    W c=needInteger("string.char",i+1,n,a);
    if (c<0 || c>255) badarg("string.char",i+1,"value out of range");
    S(s)->data[i]=(char)c;
  }
  return one(s);
}
BUILTIN(upper) {
  Str *s=S(needText("string.upper",1,n,a));
  W out=newstr(s->len);
  for (size_t i=0;i<s->len;i++) S(out)->data[i]=toupper((unsigned char)s->data[i]);
  return one(out);
}
BUILTIN(reverse) {
  Str *s=S(needText("string.reverse",1,n,a));
  W out=newstr(s->len);
  for (size_t i=0;i<s->len;i++) S(out)->data[i]=s->data[s->len-i-1];
  return one(out);
}
BUILTIN(lower) {
  Str *s=S(needText("string.lower",1,n,a));
  W out=newstr(s->len);
  for (size_t i=0;i<s->len;i++) S(out)->data[i]=tolower((unsigned char)s->data[i]);
  return one(out);
}
BUILTIN(slen) { return one(integer(S(needText("string.len",1,n,a))->len)); }
#ifdef NULA_DYNAMIC_LOAD
static W dumpFunction(W fn,int strip);
#endif
BUILTIN(dump) {
  if (!IS(A(0),FN)) expected("string.dump",1,"function",n,a);
#ifdef NULA_DYNAMIC_LOAD
  return dumpFunction(a[0],truth(A(1)));
#else
  failAt("unable to dump given function");
#endif
}

static void literalTo(Buffer *b,W v,int argno) {
  char tmp[64];
  if (IS(v,STR)) {
    Str *s=S(v);
    append(b,"\"",1);
    for (size_t i=0;i<s->len;i++) {
      unsigned char c=s->data[i];
      if (c=='"' || c=='\\' || c=='\n') append(b,"\\",1);
      else if (iscntrl(c)) {
        int len=snprintf(tmp,sizeof tmp,isdigit((unsigned char)s->data[i+1])?"\\%03d":"\\%d",c);
        append(b,tmp,len);
        continue;
      }
      append(b,s->data+i,1);
    }
    append(b,"\"",1);
  } else if (IS(v,FLOAT)) {
    double x=B(v)->f;
    if (isnan(x)) append(b,"(0/0)",5);
    else if (isinf(x)) append(b,x<0?"-1e9999":"1e9999",x<0?7:6);
    else {
      int len=snprintf(tmp,sizeof tmp,"%a",x);
      /* %q emits Lua source, even in a decimal-comma locale. */
      for (int i=0;i<len;i++) if (tmp[i]==',') tmp[i]='.';
      append(b,tmp,len);
    }
  } else if (tag(v)==INT && unbox(v)==LLONG_MIN) append(b,"0x8000000000000000",18);
  else if (tag(v)==INT || !v || v==YES || v==NO) appendStr(b,stringify(v));
  else badarg("string.format",argno,"value has no literal form");
}

static void specError(const char *spec,int unknown) {
  char why[96];
  snprintf(why,sizeof why,unknown ? "invalid conversion '%s' to 'format'" :
           "invalid conversion specification: '%s'",spec);
  failAt(why);
}

/* Only validated specs with bounded width and precision reach snprintf.
 * Lua integer conversions use the full 64-bit range. */
static void checkSpec(const char *spec,const char *flags,int precision) {
  const char *p=spec+1;
  p+=strspn(p,flags);
  if (*p=='0') specError(spec,0);
  for (int i=0;i<2 && isdigit((unsigned char)*p);i++) p++;
  if (precision && *p=='.') {
    p++;
    for (int i=0;i<2 && isdigit((unsigned char)*p);i++) p++;
  }
  if (!*p || p[1]) specError(spec,0);
}
BUILTIN(format) {
  Str *fmt=S(needText("string.format",1,n,a));
  Buffer b={0};
  int argno=1;
  for (size_t i=0;i<fmt->len;i++) {
    if (fmt->data[i]!='%') { append(&b,fmt->data+i,1); continue; }
    size_t start=i++;
    if (fmt->data[i]=='%') { append(&b,"%",1); continue; }
    if (++argno>n) badarg("string.format",argno,"no value");
    W v=a[argno-1];
    if (fmt->data[i]=='s' && IS(v,STR)) { appendStr(&b,v); continue; }
    if (fmt->data[i]=='d' && tag(v)==INT) {
      size_t len;
      char digits[32];
      const char *s=decimal(unbox(v),digits,&len);
      append(&b,s,len);
      continue;
    }
    while (i<fmt->len && fmt->data[i] && strchr("-+# 0123456789.",fmt->data[i])) i++;
    if (i-start>=22) failAt("invalid format (too long)");
    char spec[26],buf[512];
    size_t off=i-start;
    memcpy(spec,fmt->data+start,off+1);
    spec[off+1]=0;
    char c=spec[off];
    int len=0;
    switch (c) {
      case 's': {
        Str *s=S(display(v));
        if (off==1) { append(&b,s->data,s->len); continue; }
        if (memchr(s->data,0,s->len)) badarg("string.format",argno,"string contains zeros");
        checkSpec(spec,"-",1);
        if (s->len>=100 && !strchr(spec,'.')) { append(&b,s->data,s->len); continue; }
        len=snprintf(buf,sizeof buf,spec,s->data);
        break;
      }
      case 'q':
        if (off>1) failAt("specifier '%q' cannot have modifiers");
        literalTo(&b,v,argno);
        continue;
      case 'p':
        checkSpec(spec,"-",0);
        if (tag(v)<=FLOAT) {
          spec[off]='s';
          len=snprintf(buf,sizeof buf,spec,"(null)");
        } else len=snprintf(buf,sizeof buf,spec,PTR(void,pointerIdentity(v)));
        break;
      case 'c':
        checkSpec(spec,"-",0);
        len=snprintf(buf,sizeof buf,spec,(int)(needInteger("string.format",argno,n,a)&255));
        break;
      case 'd': case 'i': case 'u': case 'o': case 'x': case 'X': {
        W val=needInteger("string.format",argno,n,a);
        int sign=c=='d'||c=='i';
        checkSpec(spec,sign?"-+0 ":c=='u'?"-0":"-#0",1);
        spec[off++]='l'; spec[off++]='l'; spec[off++]=c; spec[off]=0;
        len=sign?snprintf(buf,sizeof buf,spec,(long long)val):
                 snprintf(buf,sizeof buf,spec,(unsigned long long)val);
        break;
      }
      case 'a': case 'A': case 'e': case 'E': case 'f': case 'g': case 'G': {
        double x=number(needNumber("string.format",argno,n,a));
        checkSpec(spec,"-+#0 ",1);
        len=snprintf(buf,sizeof buf,spec,x);
        break;
      }
      default: specError(spec,1);
    }
    if (len<0 || (size_t)len>=sizeof buf) failAt("invalid format result");
    append(&b,buf,len);
  }
  return one(built(&b));
}

/* Flatten right-associated chains of primitive operands into one copy.
 * Metamethod calls still observe the original right-to-left reductions. */
static W catList(W n,W *items) {
  char digits[16][32];
  const char *partData[16];
  size_t lengths[16], total=0;
  if (n<2 || n>16) failAt("invalid concatenation");
  for (W i=0;i<n;i++) {
    W x=items[i];
    if (tag(x)!=STR && tag(x)!=INT && tag(x)!=FLOAT) {
      W value=items[n-1];
      for (W j=n-1;j>0;j--) value=concat(items[j-1],value);
      return value;
    }
    partData[i]=part(x,digits[i],&lengths[i]);
    total+=lengths[i];
  }
  W out=newstr(total);
  char *dst=S(out)->data;
  for (W i=0;i<n;i++) {
    memcpy(dst,partData[i],lengths[i]);
    dst+=lengths[i];
  }
  return out;
}

/* Only used for a noncaptured local whose sole reads are length and
 * self-append. Never extend a literal or a value exposed to a metamethod. */
static W appendPrivate(W x,W y,W origins) {
  if (!IS(x,STR) || (tag(y)!=STR && tag(y)!=INT && tag(y)!=FLOAT)) {
    if (IS(x,STR)) S(x)->room=0;
    return concatNamed(x,y,origins);
  }
  size_t len=S(x)->len, n;
  char buf[32];
  const char *data=part(y,buf,&n);
  if (!S(x)->room || len+n>S(x)->room) {
    size_t cap=len+n;
    if (cap<INT_MAX/2-16) cap=cap*2+16;
    W tmp=newstr(cap);
    S(tmp)->room=cap;
    memcpy(S(tmp)->data,S(x)->data,len);
    x=tmp;
  }
  memcpy(S(x)->data+len,data,n);
  S(x)->len=len+n;
  return x;
}
