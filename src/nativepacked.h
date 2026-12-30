/* The constants of a long list, as written by packedConstant. Integers and
 * the lengths of strings are decimal, a float is eight bytes, the lowest
 * first. */
static void loadPacked(W at,W count,const char *data) {
  for (W i=0;i<count;i++) {
    char kind=*data++;
    unsigned long long bits=0;
    if (kind=='i' || kind=='s') {
      int negative=*data=='-';
      for (data+=negative;*data!=';';data++) bits=bits*10+(*data-'0');
      if (negative) bits=-bits;
      data++;
    }
    if (kind=='d') {
      for (int k=7;k>=0;k--) bits=bits<<8 | (unsigned char)data[k];
      data+=8;
#ifdef NULA_PLUGIN
      constants[at+i]=loadFloat((W)bits);
#else
      constants[at+i]=box(FLOAT,(W)bits);
#endif
    } else if (kind=='s') {
      constants[at+i]=keyText(data,bits);
      data+=bits;
    }
    else if (kind=='i') constants[at+i]=integer((W)bits);
    else constants[at+i]=kind=='t' ? 6 : kind=='f' ? 2 : 0;
  }
}
