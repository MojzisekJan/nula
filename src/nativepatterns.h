/* A bounded Lua pattern subset. Positions and captures are offsets, so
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
    default:
      if (isdigit(c) || c=='b' || c=='f') fail("unsupported pattern escape");
      return x==c;
  }
  return isupper(c) ? !yes : !!yes;
}
static size_t atomEnd(Str *p,size_t j) {
  if (p->data[j]=='%') {
    if (j+1==p->len) fail("trailing percent in pattern");
    return j+2;
  }
  if (p->data[j]!='[') return j+1;
  j++;
  if (p->data[j]=='^') j++;
  while (j<p->len) {
    if (p->data[j]==']') return j+1;
    if (p->data[j]=='%') j++;
    j++;
  }
  fail("unfinished character class");
}
static inline __attribute__((always_inline)) int accepts(unsigned char x,Str *p,size_t j,size_t end) {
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
static int matchAt(Match *m,size_t i,size_t j,int depth) {
  if (depth>100) fail("pattern too complex");
  Str *p=m->p,*s=m->s;
  int before=m->count;
  while (j<p->len) {
    char c=p->data[j];
    if (c=='(') {
      if (m->count==MAXCAP || p->data[j+1]==')') fail("unsupported capture");
      m->lo[m->count]=i;
      m->hi[m->count++]=SIZE_MAX;
      j++;
      continue;
    }
    if (c==')') {
      int k=m->count-1;
      while (k>=0 && m->hi[k]!=SIZE_MAX) k--;
      if (k<0) fail("unbalanced capture");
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
    size_t end=atomEnd(p,j);
    char rep=p->data[end];
    if (rep=='+' || rep=='*' || rep=='?' || rep=='-') {
      size_t stop=i;
      if (rep=='+' && (stop==s->len || !accepts(s->data[stop],p,j,end))) break;
      if (rep=='+') stop++;
      while (stop<s->len && accepts(s->data[stop],p,j,end)) {
        stop++;
        if (rep=='?') break;
      }
      size_t lo=i+(rep=='+');
      if (end+1==p->len && rep!='-') {
        i=stop;
        j=end+1;
        break;
      }
      if (rep=='-') {
        for (size_t k=i;k<=stop;k++) if (matchAt(m,k,end+1,depth+1)) return 1;
      } else {
        for (size_t k=stop;k>=lo;k--) {
          if (matchAt(m,k,end+1,depth+1)) return 1;
          if (!k) break;
        }
      }
      break;
    }
    if (i>=s->len || !accepts(s->data[i],p,j,end)) break;
    i++;
    j=end;
  }
  if (j==p->len) {
    for (int k=0;k<m->count;k++) if (m->hi[k]==SIZE_MAX) fail("unfinished capture");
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
  if (index>m->count) fail("invalid capture index");
  int i=index-1;
  return bytes(m->s->data+m->lo[i],m->hi[i]-m->lo[i]);
}
BUILTIN(find) {
  Match m={.s=S(strval(A(0))),.p=S(strval(A(1)))};
  size_t i=startAt(A(2)?asint(a[2]):1,m.s->len);
  if (i>m.s->len) return one(NIL);
  if (truth(A(3))) {
    char *ptr=memmem(m.s->data+i,m.s->len-i,m.p->data,m.p->len);
    if (!ptr) return one(NIL);
    m.start=ptr-m.s->data;
    m.end=m.start+m.p->len;
  } else if (!search(&m,i,m.p->data[0]=='^')) return one(NIL);
  two(integer(m.start+1),integer(m.end));
  for (int k=1;k<=m.count;k++) results[nr++]=captured(&m,k);
  return results[0];
}
BUILTIN(matchIter) {
  Iter *it=IT(env(self,0));
  Match m={.s=S(it->a),.p=S(it->b)};
  if (!search(&m,it->pos,0)) return none();
  if (m.end==m.start) fail("empty iterator match unsupported");
  it->pos=m.end;
  if (!m.count) return one(captured(&m,0));
  nr=m.count;
  for (int i=0;i<m.count;i++) results[i]=captured(&m,i+1);
  return results[0];
}
BUILTIN(gmatch) {
  W fn=closure(d_matchIter,1), state=allocobj(ITER,sizeof(Iter));
  IT(state)->a=strval(A(0));
  IT(state)->b=strval(A(1));
  IT(state)->pos=startAt(A(2)?asint(a[2]):1,S(IT(state)->a)->len);
  capture(fn,0,state);
  return one(fn);
}
BUILTIN(gsub) {
  Match m={.s=S(strval(A(0))),.p=S(strval(A(1)))};
  W repl=A(2), limit=A(3)?asint(a[3]):(W)m.s->len+1;
  Buffer out={0};
  size_t pos=0;
  W count=0;
  int anchored=m.p->data[0]=='^';
  while (count<limit && search(&m,pos,anchored)) {
    if (m.end==m.start) fail("empty substitution unsupported");
    append(&out,m.s->data+pos,m.start-pos);
    if (IS(repl,FN)) {
      W args[MAXCAP];
      int argc=m.count?m.count:1;
      for (int k=0;k<argc;k++) args[k]=captured(&m,k+1);
      W v=invoke(repl,argc,args,0);
      appendStr(&out,truth(v)?v:captured(&m,0));
    } else {
      Str *s=S(strval(repl));
      for (size_t j=0;j<s->len;j++) {
        if (s->data[j]!='%') append(&out,s->data+j,1);
        else if (s->data[++j]=='%') append(&out,"%",1);
        else if (isdigit((unsigned char)s->data[j])) appendStr(&out,captured(&m,s->data[j]-'0'));
        else fail("invalid replacement");
      }
    }
    pos=m.end;
    count++;
    if (anchored) break;
  }
  append(&out,m.s->data+pos,m.s->len-pos);
  return two(built(&out),integer(count));
}
