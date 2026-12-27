/* Only the outer chunk collects, on loop back edges with no live
 * expression temporaries. Escaping captures are explicit heap cells. */
static int suspended;
static void mark(W x) {
  if (!isptr(x) || OBJ(x)->marked) return;
  OBJ(x)->marked=1;
  switch (OBJ(x)->type) {
    case CELL: mark(B(x)->i); break;
    case FN: for (int i=0;i<F(x)->n;i++) mark(F(x)->env[i]); break;
    case TABLE: {
      Table *t=T(x);
      mark(t->meta);
      for (size_t i=0;i<t->capacity;i++) mark(t->array[i]);
      for (size_t i=0;i<t->size;i++) { mark(t->map[i].k); mark(t->map[i].v); }
      break;
    }
    case ITER: mark(IT(x)->a); mark(IT(x)->b); mark(IT(x)->extra); break;
    case THREAD: if (!PTR(Fiber,x)->done) suspended=1; break;
  }
}
static void sweep(int all) {
  Obj **p=&heap;
  while (*p) {
    Obj *o=*p;
    if (!all && (o->marked || suspended)) {
      o->marked=0;
      p=&o->next;
      continue;
    }
    *p=o->next;
    if (o->type==TABLE) {
      if (T(o)->array!=T(o)->items) free(T(o)->array);
      if (T(o)->map!=T(o)->small) free(T(o)->map);
    }
    if (o->type==THREAD) { free(PTR(Fiber,o)->code.uc_stack.ss_sp); free(PTR(Fiber,o)->args); }
    if (o->type==FILEOBJ && B(o)->file) fclose(B(o)->file);
    allocated-=o->bytes;
    recycle(o);
  }
}
static W collect(W count,W *locals) {
  if (allocated<limit) return NIL;
  suspended=0;
  mark(library); mark(methods); mark(filemethods);
  for (W i=0;i<nconstants;i++) mark(constants[i]);
  for (W i=0;i<count;i++) mark(locals[i]);
  sweep(0);
  limit=allocated*2+4194304;
  return NIL;
}
static W finish(void) {
  sweep(1);
  while (pages) {
    Page *prev=pages->prev;
    free(pages);
    pages=prev;
  }
  free(constants);
  return NIL;
}
static W literal(W i) { return constants[i]; }
static W initLocals(W n,W *p) { memset(p,0,n*sizeof(W)); return NIL; }
