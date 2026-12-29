/* Native Nula chunks. The platform prefix follows the Lua 5.4 convention.
 * The private payload is length-delimited Lua source. Always pass it back
 * through the parser and Leng compiler, never load bytes as machine code. */
static const unsigned char dumpHeader[]={
  27,'L','u','a',0x54,0,25,147,13,10,26,10,4,8,8,120,86,0,0,0,0,0,0,
  0,0,0,0,0,40,119,64
};
static const char dumpTag[]="Nula-Leng-1";
static W dumpFunction(W fn,int strip) {
  materialize(fn);
  const FunctionInfo *body=bodyInfo(F(fn)->fn);
  if (!body) fail("unable to dump given function");
  /* A second dump may request source information again. It can only
   * record the placeholder name, never recover stripped debug records. */
  int anonymous=strip || (body->unit<0 && isStripped(body->unit));
  W name=strip ? text("") : body->unit<0 ? compiledSource(body->unit) :
    originalSource(body->unit);
  /* Generate the padding only on demand. Storing it for every function
   * would take quadratic space in a large source file. */
  size_t padding=body->line>0 ? body->line-1 : 0;
  uint64_t sizes[]={S(name)->len,padding+body->frontLen+body->textLen};
  for (int i=1;i<body->entry;i++) sizes[1]+=4;
  unsigned char flags=(anonymous?1:0) | (body->entry<<1);
  Buffer buf={0};
  append(&buf,(const char*)dumpHeader,sizeof dumpHeader);
  append(&buf,dumpTag,sizeof dumpTag);
  append(&buf,(const char*)&flags,1);
  append(&buf,(const char*)sizes,sizeof sizes);
  appendStr(&buf,name);
  for (size_t i=0;i<padding;i++) append(&buf,"\n",1);
  append(&buf,body->front,body->frontLen);
  append(&buf,body->text,body->textLen);
  for (int i=1;i<body->entry;i++) append(&buf," end",4);
  return one(built(&buf));
}
static W badBinary(W name,const char *why) {
  const char *s=S(name)->data;
  if (*s=='=' || *s=='@') s++;
  else if (*s==27) s="binary string";
  return two(NIL,cat(text(s),cat(text(": bad binary format ("),cat(text(why),text(")")))));
}
static W loadBinary(W src,W name,W globals) {
  const unsigned char *data=(const unsigned char*)S(src)->data;
  size_t len=S(src)->len, at=0;
  const char *shortChunk="truncated chunk";
  for (;at<sizeof dumpHeader;at++) {
    if (at>=len) return badBinary(name,shortChunk);
    if (data[at]!=dumpHeader[at])
      return badBinary(name,at<4?"not a binary chunk":at==4?"version mismatch":
        at==5?"format mismatch":at<12?"corrupted chunk":at==12?"Instruction size mismatch":
        at==13?"lua_Integer size mismatch":at==14?"lua_Number size mismatch":
        at<23?"integer format mismatch":"float format mismatch");
  }
  uint64_t sizes[2];
  if (len-at<sizeof dumpTag+1+sizeof sizes) return badBinary(name,shortChunk);
  if (memcmp(data+at,dumpTag,sizeof dumpTag)) return badBinary(name,"incompatible chunk format");
  at+=sizeof dumpTag;
  unsigned flags=data[at++];
  memcpy(sizes,data+at,sizeof sizes);
  at+=sizeof sizes;
  if (sizes[0]>len-at || sizes[1]>len-at-sizes[0]) return badBinary(name,shortChunk);
  W original=(flags&1)?text("=?"):bytes((const char*)data+at,sizes[0]);
  W source=bytes((const char*)data+at+sizes[0],sizes[1]);
  return compileUnit(source,original,globals,flags>>1,flags&1,0);
}
