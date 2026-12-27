/* Lua binary layouts on Linux x86-64. The same layout reader drives
 * pack, unpack and packsize, including X alignment-only directives. */
typedef struct {
  const char *name;
  const unsigned char *p;
  int little, alignment;
} Layout;
typedef struct { int kind, size, pad; } Field;
enum { FSkip, FPad, FAlign, FSigned, FUnsigned, FReal, FFixed, FString, FZero };
static Layout layout(const char *name,W n,W *a) {
  W spec=needText(name,1,n,a);
  return (Layout){name,(const unsigned char *)S(spec)->data,1,1};
}
static int readSize(Layout *f,int fallback,int integral) {
  if (!isdigit(*f->p)) return fallback;
  int size=0;
  while (isdigit(*f->p) && size<=(INT_MAX-9)/10) size=10*size+(*f->p++-'0');
  if (integral && (size<1 || size>16)) {
    char msg[72];
    snprintf(msg,sizeof msg,"integral size (%d) out of limits [1,16]",size);
    failAt(msg);
  }
  return size;
}
static Field option(Layout *f) {
  Field item={FSkip,0,0};
  int c=*f->p++;
  switch (c) {
    case '<': case '=': f->little=1; break;
    case '>': f->little=0; break;
    case '!': f->alignment=readSize(f,8,1); break;
    case ' ': break;
    case 'x': item.kind=FPad; item.size=1; break;
    case 'X': item.kind=FAlign; break;
    case 'z': item.kind=FZero; break;
    case 'c':
      item.kind=FFixed;
      item.size=readSize(f,-1,0);
      if (item.size<0) failAt("missing size for format option 'c'");
      break;
    case 's': item.kind=FString; item.size=readSize(f,8,1); break;
    case 'f': case 'd': case 'n':
      item.kind=FReal;
      item.size=c=='f'?4:8;
      break;
    case 'b': case 'B': case 'h': case 'H': case 'l': case 'L':
    case 'j': case 'J': case 'i': case 'I': case 'T':
      item.kind=islower(c)?FSigned:FUnsigned;
      switch (tolower(c)) {
        case 'b': item.size=1; break;
        case 'h': item.size=2; break;
        case 'i': item.size=readSize(f,4,1); break;
        default: item.size=8;
      }
      break;
    default: {
      char msg[64];
      snprintf(msg,sizeof msg,"invalid format option '%c'",c);
      failAt(msg);
    }
  }
  return item;
}
static Field nextField(Layout *f,size_t offset) {
  Field item=option(f);
  int align=item.kind==FFixed ? 1 : item.size;
  if (item.kind==FAlign) {
    Field next={0};
    if (*f->p) next=option(f);
    if (!next.size || next.kind==FFixed) badarg(f->name,1,"invalid next option for option 'X'");
    align=next.size;
  }
  if (align>f->alignment) align=f->alignment;
  if (align>1) {
    if (align&(align-1)) badarg(f->name,1,"format asks for alignment not power of 2");
    item.pad=(-offset)&(align-1);
  }
  return item;
}
static void zeros(Buffer *b,size_t n) {
  static const char zero[256]={0};
  while (n>=sizeof zero) { append(b,zero,sizeof zero); n-=sizeof zero; }
  append(b,zero,n);
}
static void packBits(Buffer *b,int little,Field f,uint64_t bits) {
  /* The target is little-endian. Materialize all 16 bytes, then take
   * the low-order prefix (little-endian) or suffix (big-endian). */
  uint64_t extension=f.kind==FSigned && (bits>>63) ? UINT64_MAX : 0;
  if (little) {
    uint64_t data[2]={bits,extension};
    append(b,(const char *)data,f.size);
  } else {
    uint64_t data[2]={extension,__builtin_bswap64(bits)};
    append(b,(const char *)data+sizeof data-f.size,f.size);
  }
}
BUILTIN(spack) {
  Layout f=layout("string.pack",n,a);
  Buffer b={0};
  int index=1;
  while (*f.p) {
    Field item=nextField(&f,b.len);
    int size=item.size;
    zeros(&b,item.pad);
    if (item.kind==FPad) zeros(&b,1);
    if (item.kind<=FAlign) continue;
    if (++index>n) badarg(f.name,index,item.kind>=FFixed?
                           "string expected, got nil":"number expected, got nil");
    if (item.kind>=FFixed) {
      Str *s=S(needText(f.name,index,n,a));
      if (item.kind==FFixed && s->len>(size_t)size) badarg(f.name,index,"string longer than given size");
      if (item.kind==FString) {
        if (size<8 && s->len>=(UINT64_C(1)<<(size*8)))
          badarg(f.name,index,"string length does not fit in given size");
        packBits(&b,f.little,item,s->len);
      }
      if (item.kind==FZero && memchr(s->data,0,s->len)) badarg(f.name,index,"string contains zeros");
      append(&b,s->data,s->len);
      if (item.kind==FZero) zeros(&b,1);
      if (item.kind==FFixed) zeros(&b,size-s->len);
    } else {
      uint64_t bits=0;
      if (item.kind==FReal) {
        double d=number(needNumber(f.name,index,n,a));
        if (size==8) memcpy(&bits,&d,8);
        else { float single=d; memcpy(&bits,&single,4); }
      } else {
        W x=needInteger(f.name,index,n,a);
        if (size<8 && item.kind==FSigned) {
          W limit=(W)1<<(size*8-1);
          if (x < -limit || x>=limit) badarg(f.name,index,"integer overflow");
        } else if (size<8 && (uint64_t)x>=(UINT64_C(1)<<(size*8))) badarg(f.name,index,"unsigned overflow");
        bits=x;
      }
      packBits(&b,f.little,item,bits);
    }
  }
  return one(built(&b));
}
BUILTIN(packsize) {
  Layout f=layout("string.packsize",n,a);
  size_t total=0;
  while (*f.p) {
    Field item=nextField(&f,total);
    if (item.kind==FString || item.kind==FZero) badarg(f.name,1,"variable-length format");
    total+=item.size+item.pad;
    if (total>INT_MAX) badarg(f.name,1,"format result too large");
  }
  return one(integer(total));
}
static uint64_t readBits(const unsigned char *data,Field f,int little) {
  uint64_t bits=0;
  for (int i=0;i<f.size;i++) {
    unsigned char c=data[little?i:f.size-i-1];
    if (i<8) bits|=(uint64_t)c<<(8*i);
    else if (c!=(f.kind==FSigned && (bits>>63)?255:0)) {
      char msg[80];
      snprintf(msg,sizeof msg,"%d-byte integer does not fit into Lua Integer",f.size);
      failAt(msg);
    }
  }
  if (f.kind==FSigned && f.size<8) {
    uint64_t sign=UINT64_C(1)<<(8*f.size-1);
    bits=(bits^sign)-sign;
  }
  return bits;
}
BUILTIN(sunpack) {
  Layout f=layout("string.unpack",n,a);
  Str *s=S(needText(f.name,2,n,a));
  size_t pos=startAt(A(2)?needInteger(f.name,3,n,a):1,s->len);
  if (pos>s->len) badarg(f.name,3,"initial position out of string");
  nr=0;
  while (*f.p) {
    Field item=nextField(&f,pos);
    pos+=item.pad;
    if (pos>s->len || (size_t)item.size>s->len-pos) badarg(f.name,2,"data string too short");
    const char *ptr=s->data+pos;
    pos+=item.size;
    if (item.kind<=FAlign) continue;
    if (nr>=MAXVALUES-1) failAt("too many results");
    if (item.kind==FZero) {
      const char *end=memchr(ptr,0,s->len-pos);
      if (!end) badarg(f.name,2,"unfinished string for format 'z'");
      results[nr++]=bytes(ptr,end-ptr);
      pos+=1+(end-ptr);
    } else if (item.kind==FFixed) results[nr++]=bytes(ptr,item.size);
    else {
      uint64_t bits=readBits((const unsigned char *)ptr,item,f.little);
      if (item.kind==FString) {
        if (bits>s->len-pos) badarg(f.name,2,"data string too short");
        results[nr++]=bytes(s->data+pos,bits);
        pos+=bits;
      } else if (item.kind==FReal) {
        double d;
        if (item.size==8) memcpy(&d,&bits,8);
        else { float single; memcpy(&single,&bits,4); d=single; }
        results[nr++]=real(d);
      } else results[nr++]=integer((W)bits);
    }
  }
  results[nr++]=integer(pos+1);
  return results[0];
}
