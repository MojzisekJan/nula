# A loaded chunk uses the application's tagged values, call stack, result
# buffer and collector. Only its code, source information and constants
# belong to the shared object. Keep both sides of the ABI in this file.
proc apiTypes(api: NativeApi): string =
  result = "typedef struct {\n" & api.fields & """
  W (*newString)(const char*,size_t);
  W (*newFloat)(W);
  W (*newClosure)(W,Body,int);
} NativeOps;
typedef struct {
  Body *functions;
  FunctionInfo *info;
  size_t count;
  W *constants;
  size_t nconstants;
} NativeCode;
typedef const NativeCode *(*InstallChunk)(const NativeOps*,size_t,W);
"""

proc apiInit(api: NativeApi): string =
  result = "static W loadFloat(W bits){return box(FLOAT,bits);}\n" &
    "static const NativeOps hostOps={\n" & api.init &
    ".newString=bytes,.newFloat=loadFloat,.newClosure=pluginClosure};\n"

proc pluginLeng*(source,name: string; error: var string): string =
  var d = newDynamic()
  # A loaded chunk can run inside any expression. Never collect as
  # though its own locals were the complete root set of the application.
  d.unit = -1
  d.mutableEnv = true
  d.tracing = true
  d.saveBodies = true
  error = ""
  result = ""
  try:
    let lines = functionLines(source,name,error)
    let t = parse(source,name,error)
    var api = NativeApi(fields: "",init: "",wrappers: "")
    let declarations = imports(api)
    var support = "#define NULA_PLUGIN 1\n#define NULA_DYNAMIC_LOAD 1\n#include <stddef.h>\ntypedef NI64 W;\ntypedef W (*Body)(W,W,W*);\n" &
      InfoLib & apiTypes(api) & "static const NativeOps *api;\n" & api.wrappers
    var functions = "static Body bodies[]={"
    var direct = ""
    var bodies = ""
    lowerUnit(d,t,lines,source,support,functions,direct,bodies)
    support.add functions & "};\nstatic FunctionInfo info[]={" & d.metadata & "};\n"
    support.add "static W constants[" & $(d.constants+1) & "];\n"
    support.add "static NativeCode code={bodies,info," & $t.functions.len & ",constants," & $d.constants & "};\n"
    support.add """
static W unit;
static W literal(W index){return constants[index];}
static W makeFn(W index,W n){return api->newClosure(unit,bodies[index],(int)n);}
static W here(W unused,W line){return api->here(unit,line);}
static W atLine(W unused,W line){return api->atLine(unit,line);}
static W step(W unused,W line){return api->step(unit,line);}
static W bytes(const char *s,size_t n){return api->newString(s,n);}
static W keyText(const char *s,size_t n){return api->newString(s,n);}
static W loadFloat(W bits){return api->newFloat(bits);}
""" & PackedLib & """__attribute__((visibility("default")))
const NativeCode *install_leng_v2(const NativeOps *ops,size_t size,W id){
  if (size!=sizeof(NativeOps)) return NULL;
  api=ops;
  unit=id;
  for (size_t i=0;i<code.count;i++) info[i].unit=id;
"""
    support.add d.init & "return &code;\n}\n"
    result = "(.nif27)\n(stmts\n (emit " & escape(support,false) & ")\n" & declarations & bodies & ")\n"
  except:
    if d.reason.len > 0: error = d.reason
    elif error.len == 0: error = "unable to lower chunk to Leng"
