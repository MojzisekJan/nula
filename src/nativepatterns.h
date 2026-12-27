/* Lua byte patterns. Positions and captures are offsets, so
 * both the subject and classes can include embedded zero bytes. */
enum { MAXCAP=32 };
typedef struct {
  Str *s,*p;
  size_t lo[MAXCAP], hi[MAXCAP], start, end;
  int count;
} Match;
static inline int classMatch(unsigned char x,unsigned char c) {
  /* Common positive classes need a single lookup in the C locale. */
  switch (c) {
    case 'a': return isalpha(x);
    case 'd': return isdigit(x);
    case 'w': return isalnum(x);
    case 's': return isspace(x);
  }
  int yes;
  switch (tolower(c)) {
    case 'a': yes=isalpha(x); break;
    case 'c': yes=iscntrl(x); break;
    case 'd': yes=isdigit(x); break;
    case 'g': yes=isgraph(x); break;
    case 'l': yes=islower(x); break;
    case 'p': yes=ispunct(x); break;
    case 's': yes=isspace(x); break;
    case 'u': yes=isupper(x); break;
    case 'w': yes=isalnum(x); break;
    case 'x': yes=isxdigit(x); break;
    case 'z': yes=x==0; break;
    default: return x==c;
  }
  return isupper(c) ? !yes : !!yes;
}
static size_t atomEnd(Str *p,size_t j) {
  if (p->data[j]=='%') {
    if (j+1==p->len) failAt("malformed pattern (ends with '%')");
    return j+2;
  }
  if (p->data[j]!='[') return j+1;
  j++;
  if (p->data[j]=='^') j++;
  if (p->data[j]==']') j++;
  while (j<p->len) {
    if (p->data[j]==']') return j+1;
    if (p->data[j]=='%') j++;
    j++;
  }
  failAt("malformed pattern (missing ']')");
}
FAST int accepts(unsigned char x,Str *p,size_t j,size_t end) {
  const unsigned char *s=(unsigned char *)p->data;
  if (s[j]=='.') return 1;
  if (s[j]=='%') return classMatch(x,s[j+1]);
  if (s[j]!='[') return x==s[j];
  int invert=s[++j]=='^';
  j+=invert;
  while (j<end-1) {
    if (s[j]=='%') {
      if (classMatch(x,s[j+1])) return !invert;
      j+=2;
    } else if (j+2<end-1 && s[j+1]=='-') {
      if (x>=s[j] && x<=s[j+2]) return !invert;
      j+=3;
    } else if (x==s[j++]) return !invert;
  }
  return invert;
}
static void invalidCapture(int i) {
  char msg[40];
  snprintf(msg,sizeof msg,"invalid capture index %%%d",i);
  failAt(msg);
}
static int matchAt(Match *m,size_t i,size_t j,int depth) {
  if (depth>=200) failAt("pattern too complex");
  Str *p=m->p,*s=m->s;
  int before=m->count;
  while (j<p->len) {
    char c=p->data[j];
    if (c=='(') {
      if (m->count==MAXCAP) failAt("too many captures");
      int position=p->data[j+1]==')';
      m->lo[m->count]=i;
      m->hi[m->count++]=position ? SIZE_MAX-1 : SIZE_MAX;
      j+=1+position;
      continue;
    }
    if (c==')') {
      int k=m->count-1;
      while (k>=0 && m->hi[k]!=SIZE_MAX) k--;
      if (k<0) failAt("invalid pattern capture");
      m->hi[k]=i;
      if (matchAt(m,i,j+1,depth+1)) return 1;
      m->hi[k]=SIZE_MAX;
      break;
    }
    if (c=='$' && j+1==p->len) {
      if (i!=s->len) break;
      j++;
      continue;
    }
    if (c=='%') {
      unsigned char code=p->data[j+1];
      if (isdigit(code)) {
        int k=code-'1';
        if (k<0 || k>=m->count || m->hi[k]==SIZE_MAX) invalidCapture(k+1);
        size_t len=m->hi[k]-m->lo[k];
        if (len>s->len-i || memcmp(s->data+i,s->data+m->lo[k],len)) break;
        i+=len;
        j+=2;
        continue;
      }
      if (code=='b') {
        if (j+3>=p->len) failAt("malformed pattern (missing arguments to '%b')");
        char open=p->data[j+2], close=p->data[j+3];
        if (i==s->len || s->data[i++]!=open) break;
        size_t level=1;
        while (i<s->len && level) {
          if (s->data[i]==close) level--;
          else if (s->data[i]==open) level++;
          i++;
        }
        if (level) break;
        j+=4;
        continue;
      }
      if (code=='f') {
        if (p->data[j+2]!='[') failAt("missing '[' after '%f' in pattern");
        size_t end=atomEnd(p,j+2);
        if (accepts(i?s->data[i-1]:0,p,j+2,end) || !accepts(s->data[i],p,j+2,end)) break;
        j=end;
        continue;
      }
    }
    size_t end=atomEnd(p,j);
    char rep=p->data[end];
    if (rep=='-') {
      /* Lazy repetition can stop at the very first suffix. Scanning the
       * rest of the subject first would make gmatch('.-,') quadratic. */
      for (;;) {
        if (matchAt(m,i,end+1,depth+1)) return 1;
        if (i==s->len || !accepts(s->data[i],p,j,end)) break;
        i++;
      }
      break;
    }
    if (rep=='+' || rep=='*' || rep=='?') {
      size_t stop=i;
      if (rep=='+' && (stop==s->len || !accepts(s->data[stop],p,j,end))) break;
      if (rep=='+') stop++;
      while (stop<s->len && accepts(s->data[stop],p,j,end)) {
        stop++;
        if (rep=='?') break;
      }
      size_t lo=i+(rep=='+');
      if (end+1==p->len) {
        i=stop;
        j=end+1;
        break;
      }
      for (size_t k=stop;k>=lo;k--) {
        if (matchAt(m,k,end+1,depth+1)) return 1;
        if (!k) break;
      }
      break;
    }
    if (i>=s->len || !accepts(s->data[i],p,j,end)) break;
    i++;
    j=end;
  }
  if (j==p->len) {
    m->end=i;
    return 1;
  }
  m->count=before;
  return 0;
}
static int search(Match *m,size_t i,int anchored) {
  for (;i<=m->s->len;i++) {
    m->count=0;
    m->start=i;
    if (matchAt(m,i,anchored,0)) return 1;
    if (anchored) break;
  }
  return 0;
}
static W captured(Match *m,int index) {
  if (!index || (!m->count && index==1)) return bytes(m->s->data+m->start,m->end-m->start);
  if (index>m->count) invalidCapture(index);
  int i=index-1;
  if (m->hi[i]==SIZE_MAX) failAt("unfinished capture");
  if (m->hi[i]==SIZE_MAX-1) return integer(m->lo[i]+1);
  return bytes(m->s->data+m->lo[i],m->hi[i]-m->lo[i]);
}
BUILTIN(find) {
  Match m={.s=S(needText("string.find",1,n,a)),.p=S(needText("string.find",2,n,a))};
  size_t i=startAt(A(2)?needInteger("string.find",3,n,a):1,m.s->len);
  if (i>m.s->len) return one(NIL);
  int plain=1;
  if (!truth(A(3))) {
    for (size_t j=0;j<m.p->len;j++) if (m.p->data[j] && strchr("^$*+?.([%-",m.p->data[j])) { plain=0; break; }
  }
  if (plain) {
    char *ptr=memmem(m.s->data+i,m.s->len-i,m.p->data,m.p->len);
    if (!ptr) return one(NIL);
    m.start=ptr-m.s->data;
    m.end=m.start+m.p->len;
  } else if (!search(&m,i,m.p->data[0]=='^')) return one(NIL);
  two(integer(m.start+1),integer(m.end));
  for (int k=1;k<=m.count;k++) results[nr++]=captured(&m,k);
  return results[0];
}
static W captureResults(Match *m) {
  if (!m->count) return one(captured(m,0));
  nr=m->count;
  for (int i=0;i<m->count;i++) results[i]=captured(m,i+1);
  return results[0];
}
BUILTIN(match) {
  Match m={.s=S(needText("string.match",1,n,a)),.p=S(needText("string.match",2,n,a))};
  size_t i=startAt(A(2)?needInteger("string.match",3,n,a):1,m.s->len);
  if (!search(&m,i,m.p->data[0]=='^')) return one(NIL);
  return captureResults(&m);
}
BUILTIN(matchIter) {
  Iter *it=IT(env(self,0));
  Match m={.s=S(it->a),.p=S(it->b)};
  if (!search(&m,it->pos,0)) return none();
  if (it->extra && m.end==(size_t)it->pos && !search(&m,it->pos+1,0)) return none();
  it->pos=m.end;
  it->extra=YES;
  return captureResults(&m);
}
BUILTIN(gmatch) {
  W fn=closure(d_matchIter,1), state=allocobj(ITER,sizeof(Iter));
  IT(state)->a=needText("string.gmatch",1,n,a);
  IT(state)->b=needText("string.gmatch",2,n,a);
  IT(state)->pos=startAt(A(2)?needInteger("string.gmatch",3,n,a):1,S(IT(state)->a)->len);
  capture(fn,0,state);
  return one(fn);
}
BUILTIN(gsub) {
  Match m={.s=S(needText("string.gsub",1,n,a)),.p=S(needText("string.gsub",2,n,a))};
  W repl=A(2), limit=A(3)?needInteger("string.gsub",4,n,a):(W)m.s->len+1;
  if (!IS(repl,FN) && !IS(repl,TABLE) && tag(repl)!=STR && tag(repl)!=INT && tag(repl)!=FLOAT)
    expected("string.gsub",3,"string/function/table",n,a);
  Buffer out={0};
  /* Delay copying unchanged spans until an actual substitution. A
   * false or nil callback result counts as a match but keeps the
   * original string object if all replacements are skipped. */
  size_t pos=0, copied=0, last=SIZE_MAX;
  int replaced=0;
  W count=0;
  int anchored=m.p->data[0]=='^';
  while (count<limit && search(&m,pos,anchored)) {
    /* Never substitute the same empty boundary twice. */
    if (m.end==last) {
      if (pos>=m.s->len) break;
      pos++;
      continue;
    }
    if (IS(repl,FN) || IS(repl,TABLE)) {
      W v;
      nonYieldable++;
      if (IS(repl,TABLE)) v=get(repl,captured(&m,1));
      else {
        W args[MAXCAP];
        int argc=m.count?m.count:1;
        for (int k=0;k<argc;k++) args[k]=captured(&m,k+1);
        v=invoke(repl,argc,args,0);
      }
      nonYieldable--;
      if (truth(v) && (tag(v)==STR || tag(v)==INT || tag(v)==FLOAT)) {
        append(&out,m.s->data+copied,m.start-copied);
        appendStr(&out,v);
        replaced=1;
        copied=m.end;
      } else if (truth(v)) {
        char msg[96];
        snprintf(msg,sizeof msg,"invalid replacement value (a %s)",typenameof(v));
        failAt(msg);
      }
    } else {
      append(&out,m.s->data+copied,m.start-copied);
      copied=m.end;
      replaced=1;
      Str *s=S(strval(repl));
      for (size_t j=0;j<s->len;j++) {
        if (s->data[j]!='%') append(&out,s->data+j,1);
        else if (s->data[++j]=='%') append(&out,"%",1);
        else if (isdigit((unsigned char)s->data[j])) appendStr(&out,captured(&m,s->data[j]-'0'));
        else failAt("invalid use of '%' in replacement string");
      }
    }
    last=pos=m.end;
    count++;
    if (anchored) break;
  }
  if (!replaced) return two(V(m.s),integer(count));
  append(&out,m.s->data+copied,m.s->len-copied);
  return two(built(&out),integer(count));
}
