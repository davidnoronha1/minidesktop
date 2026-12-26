import hljs, { type HLJSApi, type Language } from "highlight.js";

function zigLanguage(api: HLJSApi): Language {
  const KEYWORDS = {
    keyword:
      "addrspace align allowzero and anyframe anytype asm async await break callconv catch " +
      "comptime const continue defer else enum errdefer error export extern fn for if inline " +
      "linksection noalias noinline nosuspend opaque or orelse packed pub resume return struct " +
      "suspend switch test threadlocal try union unreachable usingnamespace var volatile while",
    literal: "true false null undefined",
    type:
      "anyerror bool c_char c_int c_long c_longdouble c_longlong c_short c_uint c_ulong " +
      "c_ulonglong c_ushort comptime_float comptime_int f16 f32 f64 f80 f128 isize noreturn " +
      "type usize void",
  };

  const DOC_COMMENT = {
    className: "comment",
    begin: /\/\/[!/]/,
    end: /$/,
    relevance: 5,
  };

  const LINE_COMMENT = api.COMMENT("//", "$");

  const ESCAPE = {
    className: "subst",
    begin: /\\(?:[nrt'"\\]|x[0-9a-fA-F]{2}|u\{[0-9a-fA-F]+\})/,
  };

  const STRING = {
    className: "string",
    begin: /c?"/,
    end: /"/,
    illegal: /\n/,
    contains: [ESCAPE],
  };

  const MULTILINE_STRING = {
    className: "string",
    begin: /c?\\\\/,
    end: /$/,
  };

  const CHAR = {
    className: "string",
    begin: /'(?:\\(?:[nrt'"\\]|x[0-9a-fA-F]{2}|u\{[0-9a-fA-F]+\})|[^\\'\n])'/,
  };

  const NUMBER = {
    className: "number",
    variants: [
      { begin: /\b0x[0-9a-fA-F_]+(?:\.[0-9a-fA-F_]+)?(?:[pP][+-]?[0-9_]+)?\b/ },
      { begin: /\b0o[0-7_]+\b/ },
      { begin: /\b0b[01_]+\b/ },
      { begin: /\b[0-9][0-9_]*(?:\.[0-9_]+)?(?:[eE][+-]?[0-9_]+)?\b/ },
    ],
    relevance: 0,
  };

  const INT_TYPE = {
    className: "type",
    begin: /\b[ui][0-9]+\b/,
    relevance: 0,
  };

  const BUILTIN = {
    className: "built_in",
    begin: /@[A-Za-z_][A-Za-z0-9_]*/,
    relevance: 3,
  };

  const FN_DEF = {
    className: "title.function",
    begin: /\b(?:fn)\s+([A-Za-z_][A-Za-z0-9_]*|@"[^"]+")/,
    returnBegin: true,
    contains: [
      { className: "keyword", begin: /\bfn\b/ },
      { className: "title.function", begin: /[A-Za-z_][A-Za-z0-9_]*|@"[^"]+"/, starts: { endsWithParent: true, excludeEnd: true, contains: [] } },
    ],
  };

  return {
    name: "Zig",
    aliases: ["zig", "zon"],
    keywords: KEYWORDS,
    illegal: /\/\*/,
    contains: [
      DOC_COMMENT,
      LINE_COMMENT,
      MULTILINE_STRING,
      STRING,
      CHAR,
      BUILTIN,
      FN_DEF,
      INT_TYPE,
      NUMBER,
    ],
  };
}

if (!hljs.getLanguage("zig")) {
  hljs.registerLanguage("zig", zigLanguage);
}

export default hljs;
