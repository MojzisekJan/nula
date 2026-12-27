static const char charpattern[]="[\000-\177\302-\375][\200-\277]*";
static int continuation(unsigned char c) { return (c&192)==128; }
static int decode(Str *s,W *pos) {
  size_t i=*pos;
  if (i>=s->len) return -1;
  unsigned c=(unsigned char)s->data[i++];
  if (c<128) { *pos=i; return c; }
  if (c<194 || c>244) return -1;
  int count=c<224 ? 1 : c<240 ? 2 : 3;
  unsigned cp=c & (63>>count);
  for (int j=0;j<count;j++) {
    if (i>=s->len || !continuation(s->data[i])) return -1;
    cp=cp*64+(s->data[i++]&63);
  }
  if ((count==2 && cp<2048) || (count==3 && cp<65536) ||
      (cp>=0xd800 && cp<=0xdfff) || cp>0x10ffff) return -1;
  *pos=i;
  return cp;
}
BUILTIN(ulen) {
  Str *s=S(strval(A(0)));
  W i=relative(A(1)?asint(a[1]):1,s->len)-1;
  W j=relative(A(2)?asint(a[2]):-1,s->len);
  if (i<0 || i>(W)s->len || j>(W)s->len) fail("position out of bounds");
  W count=0;
  while (i<j) {
    if (decode(s,&i)<0) return two(NIL,integer(i+1));
    count++;
  }
  return one(integer(count));
}
BUILTIN(codepoint) {
  Str *s=S(strval(A(0)));
  W first=A(1)?asint(a[1]):1;
  W i=relative(first,s->len)-1, j=relative(A(2)?asint(a[2]):first,s->len);
  if (i<0 || j>(W)s->len) fail("position out of bounds");
  nr=0;
  while (i<j) {
    int c=decode(s,&i);
    if (c<0) fail("invalid UTF-8 code");
    if (nr>=MAXVALUES) fail("too many results");
    results[nr++]=integer(c);
  }
  return resultAt(0);
}
BUILTIN(uchar) {
  W out=newstr(4*n);
  unsigned char *p=(unsigned char *)S(out)->data;
  for (W i=0;i<n;i++) {
    W c=asint(a[i]);
    if (c<0 || c>0x10ffff) fail("code point out of range");
    if (c<128) { *p++=c; continue; }
    if (c<2048) *p++=192|(c>>6);
    else {
      if (c<65536) *p++=224|(c>>12);
      else { *p++=240|(c>>18); *p++=128|((c>>12)&63); }
      *p++=128|((c>>6)&63);
    }
    *p++=128|(c&63);
  }
  S(out)->len=p-(unsigned char *)S(out)->data;
  return one(out);
}
BUILTIN(offset) {
  Str *s=S(strval(A(0)));
  W count=asint(A(1)), len=s->len;
  W i=A(2)?relative(asint(a[2]),len)-1:(count<0?len:0);
  if (i<0 || i>len) fail("position out of bounds");
  if (!count) {
    while (i>0 && continuation(s->data[i])) i--;
  } else {
    if (continuation(s->data[i])) fail("initial position is a continuation byte");
    if (count>0) count--;
    while (count>0 && i<len) {
      do i++; while (i<len && continuation(s->data[i]));
      count--;
    }
    while (count<0 && i>0) {
      do i--; while (i>0 && continuation(s->data[i]));
      count++;
    }
  }
  return one(count ? NIL : integer(i+1));
}
BUILTIN(codeIter) {
  Str *s=S(strval(A(0)));
  W i=asint(A(1));
  if (i<0) fail("invalid position");
  while (i<(W)s->len && continuation(s->data[i])) i++;
  if (i>=(W)s->len) return none();
  W start=i;
  int cp=decode(s,&i);
  if (cp<0) fail("invalid UTF-8 code");
  return two(integer(start+1),integer(cp));
}
BUILTIN(codes) {
  return give(3,(W[]){closure(d_codeIter,0),strval(A(0)),integer(0)},0);
}
