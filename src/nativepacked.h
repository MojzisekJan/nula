/* The constants of a long list, as written by packedConstant. A number is
 * eight bytes, the lowest first, so neither the byte order nor the
 * alignment of the target matters. */
static void loadPacked(W at,W count,const char *data) {
  for (W i=0;i<count;i++) {
    char kind=*data++;
    unsigned long long bits=0;
    if (kind=='i' || kind=='d' || kind=='s') {
      for (int k=7;k>=0;k--) bits=bits<<8 | (unsigned char)data[k];
      data+=8;
    }
    if (kind=='s') {
      constants[at+i]=keyText(data,bits);
      data+=bits;
    }
    else if (kind=='i') constants[at+i]=integer((W)bits);
#ifdef NULA_PLUGIN
    else if (kind=='d') constants[at+i]=loadFloat((W)bits);
#else
    else if (kind=='d') constants[at+i]=box(FLOAT,(W)bits);
#endif
    else constants[at+i]=kind=='t' ? 6 : kind=='f' ? 2 : 0;
  }
}
