/* All strings carry their byte length, including embedded zeroes. */
typedef struct { W value; size_t len, cap; } Buffer;
static void append(Buffer *b,const char *s,size_t n) {
  if (!n) return;
  if (n>INT_MAX-b->len) fail("string too long");
  if (b->len+n>b->cap) {
    b->cap=2*(b->len+n)+32;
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
BUILTIN(join) {
  W t=A(0);
  W i=A(2) ? asint(a[2]) : 1, end=A(3) ? asint(a[3]) : (W)tab(t)->length;
  W sep=A(1) ? strval(a[1]) : NIL;
  Table *array=tab(t);
  if (!array->meta && i>=1 && end>=i && end<=(W)array->length) {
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
    char buf[32];
    size_t len;
    const char *data=part(v,buf,&len);
    append(&b,data,len);
    if (j==end) break;
  }
  return one(built(&b));
}
BUILTIN(rep) {
  if (n<1) fail("bad argument #1 to 'string.rep' (string expected, got no value)");
  if (n<2) fail("bad argument #2 to 'string.rep' (number expected, got no value)");
  Str *s=S(strval(a[0]));
  W count=asint(a[1]);
  Str *sep=A(2) ? S(strval(a[2])) : NULL;
  size_t d=sep ? sep->len : 0;
  if (count<=0 || !(s->len+d)) return one(newstr(0));
  if ((uint64_t)count>INT_MAX/(s->len+d)) fail("resulting string too large");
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
  Str *s=S(strval(A(0)));
  W i=startAt(asint(A(1)),s->len), j=endAt(A(2) ? asint(a[2]) : -1,s->len);
  return one(i>=j ? newstr(0) : bytes(s->data+i,j-i));
}
BUILTIN(byte) {
  Str *s=S(strval(A(0)));
  W first=A(1) ? asint(a[1]) : 1;
  W i=startAt(first,s->len), j=endAt(A(2) ? asint(a[2]) : first,s->len);
  if (j<=i) return none();
  if (j-i>MAXVALUES) fail("too many results");
  nr=0;
  while (i<j) results[nr++]=integer((unsigned char)s->data[i++]);
  return results[0];
}
BUILTIN(char) {
  W s=newstr(n);
  for (W i=0;i<n;i++) {
    W c=asint(a[i]);
    if (c<0 || c>255) fail("byte out of range");
    S(s)->data[i]=(char)c;
  }
  return one(s);
}
BUILTIN(upper) {
  Str *s=S(strval(A(0)));
  W out=newstr(s->len);
  for (size_t i=0;i<s->len;i++) S(out)->data[i]=toupper((unsigned char)s->data[i]);
  return one(out);
}
BUILTIN(reverse) {
  Str *s=S(strval(A(0)));
  W out=newstr(s->len);
  for (size_t i=0;i<s->len;i++) S(out)->data[i]=s->data[s->len-i-1];
  return one(out);
}
BUILTIN(format) {
  Str *fmt=S(strval(A(0)));
  Buffer b={0};
  W j=1;
  for (size_t i=0;i<fmt->len;i++) {
    if (fmt->data[i]!='%') { append(&b,fmt->data+i,1); continue; }
    if (++i==fmt->len) fail("unfinished format");
    if (fmt->data[i]=='%') { append(&b,"%",1); continue; }
    if (j>=n) fail("missing format argument");
    switch (fmt->data[i]) {
      case 's': appendStr(&b,stringify(a[j])); break;
      case 'd': case 'i': appendStr(&b,integer(asint(a[j]))); break;
      default: fail("unsupported format");
    }
    j++;
  }
  return one(built(&b));
}

/* Flatten right-associated chains of primitive operands into one copy.
 * Metamethod calls still observe the original right-to-left reductions. */
static W catList(W n,W *items) {
  char digits[16][32];
  const char *partData[16];
  size_t lengths[16], total=0;
  if (n<2 || n>16) fail("invalid concatenation");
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
static W appendPrivate(W x,W y) {
  if (!IS(x,STR) || (tag(y)!=STR && tag(y)!=INT && tag(y)!=FLOAT)) {
    if (IS(x,STR)) S(x)->room=0;
    return concat(x,y);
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
