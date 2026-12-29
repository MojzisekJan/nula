#ifndef NULA_PLUGIN
/* Compile-time dependencies become independent native functions. A module
 * has its own environment cell and is initialized only on first require. */
static W loaded, preload, loaders, paths, sources, syntaxErrors, mainFn, arguments;
static W fileSources,fileErrors,moduleErrors,packageTable;
static const char *chunkName(W id);
static void markDebug(void);
static void debugLine(void);
#define NULA_DEBUG_LOCALS 1
#endif
typedef struct { const char *name; int first,last,captured; } LocalInfo;
typedef struct {
  int unit,line,last,params,vararg,upvalues;
  const char **names;
  int slots;
  const LocalInfo *locals;
  const int *lines;
#ifdef NULA_DYNAMIC_LOAD
  /* Declarations in front, and the function in the source of the unit. */
  const char *front;
  size_t frontLen;
  const char *text;
  size_t textLen;
  int entry;
#endif
} FunctionInfo;
