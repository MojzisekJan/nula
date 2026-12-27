static const char charpattern[]="[\000-\177\302-\375][\200-\277]*";
static int continuation(unsigned char c) { return (c&192)==128; }
/* Strict mode requires a Unicode scalar. Lua's lax mode additionally
 * admits surrogates and 31-bit values but never overlong encodings. */
static int decode(Str *s,W *pos,int lax) {
  size_t i=*pos;
  if (i>=s->len) return -1;
  unsigned c=(unsigned char)s->data[i++];
  if (c<128) { *pos=i; return c; }
  if (c<194 || c>253) return -1;
  int count=c<224 ? 1 : c<240 ? 2 : c<248 ? 3 : c<252 ? 4 : 5;
  unsigned cp=c & (63>>count);
  static const unsigned minimum[]={0,128,2048,65536,2097152,67108864};
  for (int j=0;j<count;j++) {
    if (i>=s->len || !continuation(s->data[i])) return -1;
    cp=cp*64+(s->data[i++]&63);
  }
  if (cp<minimum[count] || (!lax && ((cp>=0xd800 && cp<=0xdfff) || cp>0x10ffff))) return -1;
  *pos=i;
  return cp;
}
BUILTIN(ulen) {
  Str *s=S(needText("utf8.len",1,n,a));
  W i=relative(A(1)?needInteger("utf8.len",2,n,a):1,s->len)-1;
  W j=relative(A(2)?needInteger("utf8.len",3,n,a):-1,s->len);
  if (i<0 || i>(W)s->len) badarg("utf8.len",2,"initial position out of bounds");
  if (j>(W)s->len) badarg("utf8.len",3,"final position out of bounds");
  W count=0;
  int lax=truth(A(3));
  while (i<j) {
    if (decode(s,&i,lax)<0) return two(NIL,integer(i+1));
    count++;
  }
  return one(integer(count));
}
BUILTIN(codepoint) {
  Str *s=S(needText("utf8.codepoint",1,n,a));
  W first=A(1)?needInteger("utf8.codepoint",2,n,a):1;
  W i=relative(first,s->len)-1, j=relative(A(2)?needInteger("utf8.codepoint",3,n,a):first,s->len);
  if (i<0) badarg("utf8.codepoint",2,"out of bounds");
  if (j>(W)s->len) badarg("utf8.codepoint",3,"out of bounds");
  nr=0;
  int lax=truth(A(3));
  while (i<j) {
    int c=decode(s,&i,lax);
    if (c<0) failAt("invalid UTF-8 code");
    if (nr>=MAXVALUES) failAt("too many results");
    results[nr++]=integer(c);
  }
  return resultAt(0);
}
BUILTIN(uchar) {
  W out=newstr(6*n);
  unsigned char *p=(unsigned char *)S(out)->data;
  for (W i=0;i<n;i++) {
    W c=needInteger("utf8.char",i+1,n,a);
    if (c<0 || c>0x7fffffff) badarg("utf8.char",i+1,"value out of range");
    if (c<128) { *p++=c; continue; }
    int count=c<2048?1:c<65536?2:c<2097152?3:c<67108864?4:5;
    for (int j=count;j>0;j--) { p[j]=128|(c&63); c>>=6; }
    *p=(unsigned char)((0xffu<<(7-count))|c);
    p+=1+count;
  }
  S(out)->len=p-(unsigned char *)S(out)->data;
  return one(out);
}
BUILTIN(offset) {
  Str *s=S(needText("utf8.offset",1,n,a));
  W count=needInteger("utf8.offset",2,n,a), len=s->len;
  W i=A(2)?relative(needInteger("utf8.offset",3,n,a),len)-1:(count<0?len:0);
  if (i<0 || i>len) badarg("utf8.offset",3,"position out of bounds");
  if (!count) {
    while (i>0 && continuation(s->data[i])) i--;
  } else {
    if (continuation(s->data[i])) failAt("initial position is a continuation byte");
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
  Str *s=S(needText("?",1,n,a));
  W index=exactInteger(parseNumber(A(1)));
  W i=index ? unbox(index) : 0;
  if (i<0) return none();
  while (i<(W)s->len && continuation(s->data[i])) i++;
  if (i>=(W)s->len) return none();
  W start=i;
  int cp=decode(s,&i,truth(env(self,0)));
  if (cp<0 || continuation(s->data[i])) failAt("invalid UTF-8 code");
  return two(integer(start+1),integer(cp));
}
BUILTIN(codes) {
  W s=needText("utf8.codes",1,n,a);
  if (continuation(S(s)->data[0])) badarg("utf8.codes",1,"invalid UTF-8 code");
  W fn=closure(d_codeIter,1);
  capture(fn,0,BOOL(truth(A(1))));
  return give(3,(W[]){fn,s,integer(0)},0);
}
