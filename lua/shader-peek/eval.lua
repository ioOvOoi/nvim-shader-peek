local semantics = require("shader-peek.semantics")
local M = {}

local ok_ffi, ffi = pcall(require, "ffi")
local unpack_fn = table.unpack or unpack

local CONSTANTS = {
  PI = 3.14159265358979323846,
  TAU = 6.28318530717958647692,
  TWO_PI = 6.28318530717958647692,
  HALF_PI = 1.57079632679489661923,
  INV_PI = 0.31830988618379067154,
  E = 2.71828182845904523536,
  UNITY_PI = 3.14159265359,
  UNITY_TWO_PI = 6.28318530718,
  UNITY_HALF_PI = 1.57079632679,
  UNITY_INV_PI = 0.31830988618,
}

local VECTOR_CTORS = {
  float2 = { width = 2, is_int = false },
  float3 = { width = 3, is_int = false },
  float4 = { width = 4, is_int = false },
  half2 = { width = 2, is_int = false },
  half3 = { width = 3, is_int = false },
  half4 = { width = 4, is_int = false },
  vec2 = { width = 2, is_int = false },
  vec3 = { width = 3, is_int = false },
  vec4 = { width = 4, is_int = false },
  ivec2 = { width = 2, is_int = true },
  ivec3 = { width = 3, is_int = true },
  ivec4 = { width = 4, is_int = true },
  uvec2 = { width = 2, is_int = true },
  uvec3 = { width = 3, is_int = true },
  uvec4 = { width = 4, is_int = true },
  bvec2 = { width = 2, is_int = true },
  bvec3 = { width = 3, is_int = true },
  bvec4 = { width = 4, is_int = true },
}

local SCALAR_CASTS = {
  float = false,
  half = false,
  int = true,
  uint = true,
}

local function to_f32(x)
  if ok_ffi then
    return tonumber(ffi.cast("float", x))
  end
  return tonumber(string.format("%.9g", x))
end

local function is_finite(x)
  return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

local function is_numeric_vec(v)
  if type(v) ~= "table" or #v == 0 then
    return false
  end
  for i = 1, #v do
    if type(v[i]) ~= "number" or not is_finite(v[i]) then
      return false
    end
  end
  return true
end

local function trunc_zero(x)
  if x >= 0 then
    return math.floor(x)
  end
  return math.ceil(x)
end

local function ok_val(value, is_int)
  return { ok = true, value = value, is_int = is_int == true }
end

local function err_val(reason)
  return { ok = false, value = nil, is_int = false, reason = reason }
end

---@param text string
---@return { ok: boolean, value: number|nil, is_int: boolean, reason: string? }
function M.parse_number_literal(text)
  if type(text) ~= "string" then
    return err_val("expected number literal string")
  end
  local s = vim.trim(text)
  if s == "" then
    return err_val("empty number literal")
  end

  local sign = 1
  if s:sub(1, 1) == "-" then
    sign = -1
    s = s:sub(2)
  elseif s:sub(1, 1) == "+" then
    s = s:sub(2)
  end

  -- 十六进制整型字面量
  local hex_digits = s:match("^0[xX]([%da-fA-F]+)[uUlL]*$")
  if hex_digits then
    local v = tonumber(hex_digits, 16)
    if not is_finite(v) then
      return err_val("invalid hex literal: " .. text)
    end
    return ok_val(sign * v, true)
  end

  -- 十进制整型字面量（不含小数点、指数与浮点后缀）
  local int_digits = s:match("^(%d+)[uUlL]*$")
  if int_digits then
    local v = tonumber(int_digits)
    if not is_finite(v) then
      return err_val("invalid integer literal: " .. text)
    end
    return ok_val(sign * v, true)
  end

  -- 浮点字面量：去掉 f/h/l 后缀，保留字面值本身，算术运算时再按 f32 舍入
  local float_body = s:match("^(.-)[fFhHlL]?$")
  if float_body == "" or float_body == "." then
    return err_val("invalid float literal: " .. text)
  end
  local v = tonumber(float_body)
  if not is_finite(v) then
    return err_val("invalid float literal: " .. text)
  end
  return ok_val(sign * v, false)
end

local function scalar_binary(op, a, b, is_int)
  if op == "+" then
    local r = a + b
    return is_int and r or to_f32(r)
  elseif op == "-" then
    local r = a - b
    return is_int and r or to_f32(r)
  elseif op == "*" then
    local r = a * b
    return is_int and r or to_f32(r)
  elseif op == "/" then
    if b == 0 then
      return nil, "division by zero"
    end
    if is_int then
      return trunc_zero(a / b)
    end
    return to_f32(to_f32(a) / to_f32(b))
  elseif op == "%" then
    if b == 0 then
      return nil, "modulo by zero"
    end
    if is_int then
      return a - trunc_zero(a / b) * b
    end
    return to_f32(a - trunc_zero(a / b) * b)
  end
  return nil, "unsupported operator: " .. tostring(op)
end

local function apply_binary(op, lhs, rhs)
  local is_int = lhs.is_int and rhs.is_int
  local lv, rv = lhs.value, rhs.value
  local lt, rt = type(lv), type(rv)

  if lt == "number" and rt == "number" then
    local la = is_int and lv or to_f32(lv)
    local rb = is_int and rv or to_f32(rv)
    local r, errmsg = scalar_binary(op, la, rb, is_int)
    if not r or not is_finite(r) then
      return err_val(errmsg or "non-finite result")
    end
    return ok_val(r, is_int)
  elseif lt == "table" and rt == "table" then
    if not is_numeric_vec(lv) or not is_numeric_vec(rv) then
      return err_val("vector contains non-numeric component")
    end
    if #lv ~= #rv then
      return err_val("vector width mismatch")
    end
    local out = {}
    for i = 1, #lv do
      local la = is_int and lv[i] or to_f32(lv[i])
      local rb = is_int and rv[i] or to_f32(rv[i])
      local r, errmsg = scalar_binary(op, la, rb, is_int)
      if not r or not is_finite(r) then
        return err_val(errmsg or "non-finite result")
      end
      out[i] = r
    end
    return ok_val(out, is_int)
  elseif lt == "table" and rt == "number" then
    if not is_numeric_vec(lv) then
      return err_val("vector contains non-numeric component")
    end
    local out = {}
    local rb = is_int and rv or to_f32(rv)
    for i = 1, #lv do
      local la = is_int and lv[i] or to_f32(lv[i])
      local r, errmsg = scalar_binary(op, la, rb, is_int)
      if not r or not is_finite(r) then
        return err_val(errmsg or "non-finite result")
      end
      out[i] = r
    end
    return ok_val(out, is_int)
  elseif lt == "number" and rt == "table" then
    if not is_numeric_vec(rv) then
      return err_val("vector contains non-numeric component")
    end
    local out = {}
    local la = is_int and lv or to_f32(lv)
    for i = 1, #rv do
      local rb = is_int and rv[i] or to_f32(rv[i])
      local r, errmsg = scalar_binary(op, la, rb, is_int)
      if not r or not is_finite(r) then
        return err_val(errmsg or "non-finite result")
      end
      out[i] = r
    end
    return ok_val(out, is_int)
  end

  return err_val("invalid operand types")
end

local function apply_unary(op, arg)
  if op == "+" then
    return arg
  elseif op ~= "-" then
    return err_val("unsupported unary operator: " .. tostring(op))
  end

  if type(arg.value) == "number" then
    local v = arg.is_int and -arg.value or to_f32(-arg.value)
    return ok_val(v, arg.is_int)
  elseif type(arg.value) == "table" then
    if not is_numeric_vec(arg.value) then
      return err_val("vector contains non-numeric component")
    end
    local out = {}
    for i = 1, #arg.value do
      out[i] = arg.is_int and -arg.value[i] or to_f32(-arg.value[i])
    end
    return ok_val(out, arg.is_int)
  end
  return err_val("invalid unary operand")
end

local SWIZZLE_MAP = {
  x = 1,
  y = 2,
  z = 3,
  w = 4,
  r = 1,
  g = 2,
  b = 3,
  a = 4,
}

local function apply_swizzle(arg, field)
  if type(field) ~= "string" or #field < 1 or #field > 4 then
    return err_val("invalid swizzle: " .. tostring(field))
  end
  if type(arg.value) == "number" then
    local idx = SWIZZLE_MAP[field]
    if idx == 1 then
      return arg
    end
    return err_val("invalid scalar swizzle: " .. field)
  end
  if type(arg.value) ~= "table" then
    return err_val("cannot swizzle non-vector")
  end
  local out = {}
  for i = 1, #field do
    local idx = SWIZZLE_MAP[field:sub(i, i)]
    if not idx or idx > #arg.value then
      return err_val("swizzle out of range: " .. field)
    end
    if type(arg.value[idx]) ~= "number" or not is_finite(arg.value[idx]) then
      return err_val("non-numeric component in swizzle: " .. field)
    end
    out[i] = arg.value[idx]
  end
  if #out == 1 then
    return ok_val(out[1], arg.is_int)
  end
  return ok_val(out, arg.is_int)
end

-- 按分量逐个应用纯标量函数，支持标量/向量广播
local function map_fn(fn, args)
  local width = nil
  for _, a in ipairs(args) do
    if type(a.value) == "table" then
      if not is_numeric_vec(a.value) then
        return err_val("vector contains non-numeric component")
      end
      if width and width ~= #a.value then
        return err_val("vector width mismatch")
      end
      width = #a.value
    end
  end

  if not width then
    local vals = {}
    for i, a in ipairs(args) do
      vals[i] = to_f32(a.value)
    end
    local r, errmsg = fn(unpack_fn(vals))
    if not r or not is_finite(r) then
      return err_val(errmsg or "non-finite function result")
    end
    return ok_val(to_f32(r), false)
  end

  local out = {}
  for comp = 1, width do
    local vals = {}
    for i, a in ipairs(args) do
      if type(a.value) == "table" then
        vals[i] = to_f32(a.value[comp])
      else
        vals[i] = to_f32(a.value)
      end
    end
    local r, errmsg = fn(unpack_fn(vals))
    if not r or not is_finite(r) then
      return err_val(errmsg or "non-finite function result")
    end
    out[comp] = to_f32(r)
  end
  return ok_val(out, false)
end

local UNARY_MATH = {
  abs = math.abs,
  sign = function(x)
    if x > 0 then
      return 1
    elseif x < 0 then
      return -1
    end
    return 0
  end,
  floor = math.floor,
  ceil = math.ceil,
  round = function(x)
    return x >= 0 and math.floor(x + 0.5) or math.ceil(x - 0.5)
  end,
  trunc = trunc_zero,
  frac = function(x)
    return to_f32(x - math.floor(x))
  end,
  fract = function(x)
    return to_f32(x - math.floor(x))
  end,
  sqrt = function(x)
    if x < 0 then
      return nil, "sqrt of negative number"
    end
    return math.sqrt(x)
  end,
  rsqrt = function(x)
    if x <= 0 then
      return nil, "rsqrt of non-positive number"
    end
    return 1.0 / math.sqrt(x)
  end,
  inversesqrt = function(x)
    if x <= 0 then
      return nil, "inversesqrt of non-positive number"
    end
    return 1.0 / math.sqrt(x)
  end,
  exp = math.exp,
  exp2 = function(x)
    return 2.0 ^ x
  end,
  log = function(x)
    if x <= 0 then
      return nil, "log of non-positive number"
    end
    return math.log(x)
  end,
  log2 = function(x)
    if x <= 0 then
      return nil, "log2 of non-positive number"
    end
    return math.log(x) / math.log(2)
  end,
  log10 = function(x)
    if x <= 0 then
      return nil, "log10 of non-positive number"
    end
    return math.log10(x)
  end,
  sin = math.sin,
  cos = math.cos,
  tan = math.tan,
  asin = function(x)
    if x < -1 or x > 1 then
      return nil, "asin domain error"
    end
    return math.asin(x)
  end,
  acos = function(x)
    if x < -1 or x > 1 then
      return nil, "acos domain error"
    end
    return math.acos(x)
  end,
  atan = math.atan,
  radians = function(x)
    return to_f32(x * CONSTANTS.PI / 180.0)
  end,
  degrees = function(x)
    return to_f32(x * 180.0 / CONSTANTS.PI)
  end,
  saturate = function(x)
    if x < 0 then
      return 0
    elseif x > 1 then
      return 1
    end
    return x
  end,
}

local BINARY_MATH = {
  min = math.min,
  max = math.max,
  pow = function(a, b)
    return a ^ b
  end,
  atan2 = math.atan2,
  step = function(edge, x)
    return x < edge and 0.0 or 1.0
  end,
  fmod = function(x, y)
    if y == 0 then
      return nil, "fmod by zero"
    end
    return to_f32(x - trunc_zero(x / y) * y)
  end,
  mod = function(x, y)
    if y == 0 then
      return nil, "mod by zero"
    end
    return to_f32(x - y * math.floor(x / y))
  end,
}

local TERNARY_MATH = {
  clamp = function(x, lo, hi)
    if x < lo then
      return lo
    elseif x > hi then
      return hi
    end
    return x
  end,
  lerp = function(a, b, t)
    local diff = to_f32(b - a)
    return to_f32(a + to_f32(diff * t))
  end,
  mix = function(a, b, t)
    local diff = to_f32(b - a)
    return to_f32(a + to_f32(diff * t))
  end,
  smoothstep = function(edge0, edge1, x)
    local span = to_f32(edge1 - edge0)
    if span == 0 then
      return nil, "smoothstep edge0 == edge1"
    end
    local t = to_f32(to_f32(x - edge0) / span)
    if t < 0 then
      t = 0
    elseif t > 1 then
      t = 1
    end
    local t2 = to_f32(t * t)
    local poly = to_f32(3.0 - to_f32(2.0 * t))
    return to_f32(t2 * poly)
  end,
}

local function to_vec(val)
  if type(val) == "table" then
    return val
  end
  return { val }
end

local function eval_call(func_name, arg_results)
  -- 向量构造器
  local ctor = VECTOR_CTORS[func_name]
  if ctor then
    local flat = {}
    local all_int = ctor.is_int
    for _, a in ipairs(arg_results) do
      if type(a.value) == "table" then
        if not is_numeric_vec(a.value) then
          return err_val("vector contains non-numeric component")
        end
        for _, v in ipairs(a.value) do
          -- 字面量分量保持原值，不在构造时强行舍入到 f32，避免 0.2 -> 0.200000003
          table.insert(flat, ctor.is_int and trunc_zero(v) or v)
        end
      else
        table.insert(flat, ctor.is_int and trunc_zero(a.value) or a.value)
      end
      if not a.is_int then
        all_int = false
      end
    end
    -- 单标量广播，如 float3(0.5)
    if #flat == 1 and ctor.width > 1 then
      local s = flat[1]
      for i = 2, ctor.width do
        flat[i] = s
      end
    end
    if #flat ~= ctor.width then
      return err_val("constructor component count mismatch")
    end
    return ok_val(flat, ctor.is_int and all_int)
  end

  -- 标量强转
  local cast_is_int = SCALAR_CASTS[func_name]
  if cast_is_int ~= nil then
    if #arg_results ~= 1 or type(arg_results[1].value) ~= "number" then
      return err_val("scalar cast expects 1 scalar argument")
    end
    local v = arg_results[1].value
    if cast_is_int then
      return ok_val(trunc_zero(v), true)
    end
    return ok_val(to_f32(v), false)
  end

  if UNARY_MATH[func_name] then
    if #arg_results ~= 1 then
      return err_val(func_name .. " expects 1 argument")
    end
    return map_fn(UNARY_MATH[func_name], arg_results)
  end

  if BINARY_MATH[func_name] then
    if #arg_results ~= 2 then
      return err_val(func_name .. " expects 2 arguments")
    end
    return map_fn(BINARY_MATH[func_name], arg_results)
  end

  if TERNARY_MATH[func_name] then
    if #arg_results ~= 3 then
      return err_val(func_name .. " expects 3 arguments")
    end
    return map_fn(TERNARY_MATH[func_name], arg_results)
  end

  if func_name == "dot" then
    if #arg_results ~= 2 then
      return err_val("dot expects 2 arguments")
    end
    local va, vb = to_vec(arg_results[1].value), to_vec(arg_results[2].value)
    if not is_numeric_vec(va) or not is_numeric_vec(vb) then
      return err_val("dot expects numeric vectors")
    end
    if #va ~= #vb then
      return err_val("dot vector width mismatch")
    end
    local sum = 0.0
    for i = 1, #va do
      sum = to_f32(sum + to_f32(to_f32(va[i]) * to_f32(vb[i])))
    end
    return ok_val(sum, false)
  elseif func_name == "length" then
    if #arg_results ~= 1 then
      return err_val("length expects 1 argument")
    end
    local v = to_vec(arg_results[1].value)
    if not is_numeric_vec(v) then
      return err_val("length expects numeric vector")
    end
    local sum = 0.0
    for i = 1, #v do
      local c = to_f32(v[i])
      sum = to_f32(sum + to_f32(c * c))
    end
    return ok_val(to_f32(math.sqrt(sum)), false)
  elseif func_name == "distance" then
    if #arg_results ~= 2 then
      return err_val("distance expects 2 arguments")
    end
    local va, vb = to_vec(arg_results[1].value), to_vec(arg_results[2].value)
    if not is_numeric_vec(va) or not is_numeric_vec(vb) then
      return err_val("distance expects numeric vectors")
    end
    if #va ~= #vb then
      return err_val("distance vector width mismatch")
    end
    local sum = 0.0
    for i = 1, #va do
      local d = to_f32(to_f32(va[i]) - to_f32(vb[i]))
      sum = to_f32(sum + to_f32(d * d))
    end
    return ok_val(to_f32(math.sqrt(sum)), false)
  elseif func_name == "normalize" then
    if #arg_results ~= 1 or not is_numeric_vec(arg_results[1].value) then
      return err_val("normalize expects 1 vector argument")
    end
    local v = arg_results[1].value
    local sum = 0.0
    for i = 1, #v do
      local c = to_f32(v[i])
      sum = to_f32(sum + to_f32(c * c))
    end
    local len = to_f32(math.sqrt(sum))
    if len == 0 then
      return err_val("normalize of zero vector")
    end
    local out = {}
    for i = 1, #v do
      out[i] = to_f32(to_f32(v[i]) / len)
    end
    return ok_val(out, false)
  elseif func_name == "cross" then
    if #arg_results ~= 2 then
      return err_val("cross expects 2 arguments")
    end
    local a, b = arg_results[1].value, arg_results[2].value
    if not is_numeric_vec(a) or not is_numeric_vec(b) or #a ~= 3 or #b ~= 3 then
      return err_val("cross expects two vec3 arguments")
    end
    return ok_val({
      to_f32(to_f32(a[2] * b[3]) - to_f32(a[3] * b[2])),
      to_f32(to_f32(a[3] * b[1]) - to_f32(a[1] * b[3])),
      to_f32(to_f32(a[1] * b[2]) - to_f32(a[2] * b[1])),
    }, false)
  end

  local args = {}
  for i, arg in ipairs(arg_results) do args[i] = arg.value end
  local value = require('shader-peek.api').call('functions', func_name, unpack(args))
  if type(value) == 'number' and is_finite(value) then return ok_val(value, false) end
  return err_val("unsupported function: " .. tostring(func_name))
end

-- ---------------------------------------------------------------------------
-- 纯 Lua 表达式解析器（供 eval_text 与 preproc_arg 宏解析使用）
-- ---------------------------------------------------------------------------

local function strip_comments(str)
  -- 仅剥离常见行内注释，保留等长空格以免偏移出错
  local s = str:gsub("/%*.-%*/", function(m)
    return string.rep(" ", #m)
  end)
  s = s:gsub("//[^\n]*", "")
  return s
end

local function tokenize(str)
  local tokens = {}
  local i = 1
  local n = #str
  while i <= n do
    local ch = str:sub(i, i)
    if ch:match("%s") then
      i = i + 1
    elseif str:sub(i, i + 1):match("^0[xX]") then
      local s, e = str:find("^0[xX][%da-fA-F]+[uUlL]*", i)
      if not s then
        return nil, "invalid hex literal"
      end
      table.insert(tokens, { kind = "number", text = str:sub(s, e), s = s, e = e })
      i = e + 1
    elseif ch:match("%d") or (ch == "." and str:sub(i + 1, i + 1):match("%d")) then
      local s, e = str:find("^%d*%.?%d*", i)
      local rest_start = e + 1
      local exp_s, exp_e = str:find("^[eE][+-]?%d+", rest_start)
      if exp_s then
        e = exp_e
      end
      local suf_s, suf_e = str:find("^[fFhHlLuU]+", e + 1)
      if suf_s then
        e = suf_e
      end
      table.insert(tokens, { kind = "number", text = str:sub(s, e), s = s, e = e })
      i = e + 1
    elseif ch:match("[%a_]") then
      local s, e = str:find("^[%a_][%w_]*", i)
      table.insert(tokens, { kind = "ident", text = str:sub(s, e), s = s, e = e })
      i = e + 1
    elseif ch == "(" or ch == ")" or ch == "," or ch == "." or ch == "+" or ch == "-" or ch == "*" or ch == "/" or ch == "%" then
      table.insert(tokens, { kind = ch, text = ch, s = i, e = i })
      i = i + 1
    else
      return nil, "unexpected character: " .. ch
    end
  end
  return tokens
end

local function lookup_env(env, name)
  if type(env) ~= "table" or type(name) ~= "string" then
    return nil
  end
  local entry = env[name]
  if entry == nil then
    return nil
  end
  if type(entry) == "table" and entry.value ~= nil then
    local v = entry.value
    local is_int = entry.is_int == true
    return ok_val(type(v) == "number" and not is_int and to_f32(v) or v, is_int)
  elseif type(entry) == "number" then
    return ok_val(to_f32(entry), false)
  elseif type(entry) == "table" then
    return ok_val(entry, false)
  end
  return nil
end

local function parse_tokens(tokens, env)
  local pos = 1
  local function peek()
    return tokens[pos]
  end
  local function consume()
    local t = tokens[pos]
    pos = pos + 1
    return t
  end

  local parse_expr

  local function parse_primary()
    local t = peek()
    if not t then
      return nil, nil, "unexpected end of expression"
    end
    if t.kind == "number" then
      consume()
      local r = M.parse_number_literal(t.text)
      if not r.ok then
        return nil, nil, r.reason
      end
      return r, { is_literal = true, text = t.text, s = t.s, e = t.e }
    elseif t.kind == "ident" then
      consume()
      local nxt = peek()
      if nxt and nxt.kind == "(" then
        consume()
        local arg_results = {}
        local arg_metas = {}
        if peek() and peek().kind ~= ")" then
          while true do
            local ar, am, aerr = parse_expr()
            if not ar then
              return nil, nil, aerr
            end
            table.insert(arg_results, ar)
            table.insert(arg_metas, am)
            if peek() and peek().kind == "," then
              consume()
            else
              break
            end
          end
        end
        if not peek() or peek().kind ~= ")" then
          return nil, nil, "expected ')'"
        end
        consume()
        local cr = eval_call(t.text, arg_results)
        if not cr.ok then
          return nil, nil, cr.reason
        end
        return cr, { is_call = true, name = t.text, args = arg_metas }
      end
      local env_val = lookup_env(env, t.text)
      if env_val then
        return env_val, { is_const = true, text = t.text }
      end
      local cval = CONSTANTS[t.text]
      if cval ~= nil then
        return ok_val(to_f32(cval), false), { is_const = true, text = t.text }
      end
      return nil, nil, "unknown identifier: " .. t.text
    elseif t.kind == "(" then
      consume()
      local r, m, err = parse_expr()
      if not r then
        return nil, nil, err
      end
      if not peek() or peek().kind ~= ")" then
        return nil, nil, "expected ')'"
      end
      consume()
      return r, m
    end
    return nil, nil, "unexpected token: " .. tostring(t.text)
  end

  local function parse_postfix()
    local cur = peek()
    local next_tok = tokens[pos + 1]
    local third_tok = tokens[pos + 2]
    if cur and cur.kind == "ident" and next_tok and next_tok.kind == "." and third_tok and third_tok.kind == "ident" then
      local dotted = cur.text .. "." .. third_tok.text
      local dotted_val = lookup_env(env, dotted)
      if dotted_val then
        consume()
        consume()
        consume()
        return dotted_val, { is_const = true, text = dotted }
      end
    end
    local r, m, err = parse_primary()
    if not r then
      return nil, nil, err
    end
    while peek() and peek().kind == "." do
      consume()
      local ft = peek()
      if not ft or ft.kind ~= "ident" then
        return nil, nil, "expected field name after '.'"
      end
      consume()
      local sr = apply_swizzle(r, ft.text)
      if not sr.ok then
        return nil, nil, sr.reason
      end
      r = sr
      m = {}
    end
    return r, m
  end

  local function parse_unary()
    local t = peek()
    if t and (t.kind == "+" or t.kind == "-") then
      consume()
      local r, m, err = parse_unary()
      if not r then
        return nil, nil, err
      end
      if m and m.is_literal and t.kind == "-" then
        local ur = apply_unary("-", r)
        if not ur.ok then
          return nil, nil, ur.reason
        end
        return ur, { is_literal = true, text = "-" .. m.text, s = t.s, e = m.e }
      end
      local ur = apply_unary(t.kind, r)
      if not ur.ok then
        return nil, nil, ur.reason
      end
      return ur, {}
    end
    return parse_postfix()
  end

  local function parse_mul()
    local r, m, err = parse_unary()
    if not r then
      return nil, nil, err
    end
    while peek() and (peek().kind == "*" or peek().kind == "/" or peek().kind == "%") do
      local op = consume().kind
      local rr, _, rerr = parse_unary()
      if not rr then
        return nil, nil, rerr
      end
      local br = apply_binary(op, r, rr)
      if not br.ok then
        return nil, nil, br.reason
      end
      r = br
      m = {}
    end
    return r, m
  end

  local function parse_add()
    local r, m, err = parse_mul()
    if not r then
      return nil, nil, err
    end
    while peek() and (peek().kind == "+" or peek().kind == "-") do
      local op = consume().kind
      local rr, _, rerr = parse_mul()
      if not rr then
        return nil, nil, rerr
      end
      local br = apply_binary(op, r, rr)
      if not br.ok then
        return nil, nil, br.reason
      end
      r = br
      m = {}
    end
    return r, m
  end

  parse_expr = parse_add

  local r, m, err = parse_expr()
  if not r then
    return nil, nil, err
  end
  if pos <= #tokens then
    return nil, nil, "unexpected trailing token: " .. tokens[pos].text
  end
  return r, m
end

---@param str string
---@param env table|nil
---@return { ok: boolean, value: number|number[]|nil, is_int: boolean, reason: string? }
function M.eval_text(str, env)
  if type(str) ~= "string" then
    return err_val("expected string")
  end
  local cleaned = strip_comments(str)
  local tokens, tok_err = tokenize(cleaned)
  if not tokens then
    return err_val(tok_err)
  end
  if #tokens == 0 then
    return err_val("empty expression")
  end
  local res, _, parse_err = parse_tokens(tokens, env)
  if not res then
    return err_val(parse_err)
  end
  return res
end

--- 供 parse.lua 解析宏体时获取额外结构元数据
---@param str string
---@return table
function M.inspect_text(str)
  if type(str) ~= "string" then
    return err_val("expected string")
  end
  local cleaned = strip_comments(str)
  local tokens, tok_err = tokenize(cleaned)
  if not tokens then
    return err_val(tok_err)
  end
  if #tokens == 0 then
    return err_val("empty expression")
  end
  local res, meta, parse_err = parse_tokens(tokens)
  if not res then
    return err_val(parse_err)
  end
  local out = {
    ok = true,
    value = res.value,
    is_int = res.is_int,
    is_ctor = false,
    all_literals = false,
    components = nil,
  }
  if meta and meta.is_call and VECTOR_CTORS[meta.name] then
    out.is_ctor = true
    out.ctor_name = meta.name
    local comps = {}
    local all_lit = true
    for _, am in ipairs(meta.args or {}) do
      if am and am.is_literal then
        table.insert(comps, {
          text = am.text,
          col_offset_start = am.s - 1,
          col_offset_end = am.e,
        })
      else
        all_lit = false
      end
    end
    out.all_literals = all_lit
    out.components = comps
  elseif meta and meta.is_literal then
    out.components = {
      {
        text = meta.text,
        col_offset_start = meta.s - 1,
        col_offset_end = meta.e,
      },
    }
  end
  return out
end

-- ---------------------------------------------------------------------------
-- Treesitter AST 递归求值器
-- ---------------------------------------------------------------------------

local function find_binary_op(node, left, right, bufnr)
  local op_nodes = node:field("operator")
  if op_nodes and op_nodes[1] then
    return vim.treesitter.get_node_text(op_nodes[1], bufnr)
  end
  for child in node:iter_children() do
    if not child:named() and not child:equal(left) and not child:equal(right) then
      local txt = vim.trim(vim.treesitter.get_node_text(child, bufnr))
      if txt ~= "" then
        return txt
      end
    end
  end
  return nil
end

local function find_unary_op(node, arg, bufnr)
  local op_nodes = node:field("operator")
  if op_nodes and op_nodes[1] then
    return vim.treesitter.get_node_text(op_nodes[1], bufnr)
  end
  for child in node:iter_children() do
    if not child:named() and not child:equal(arg) then
      local txt = vim.trim(vim.treesitter.get_node_text(child, bufnr))
      if txt ~= "" then
        return txt
      end
    end
  end
  return nil
end

local function eval_node_impl(node, bufnr, env)
  if not node then
    return err_val("nil node")
  end
  bufnr = (bufnr == nil or bufnr == 0) and vim.api.nvim_get_current_buf() or bufnr
  local ntype = node:type()

  if ntype == "number_literal" or ntype == "float" or ntype == "signed_integer" or ntype == "unsigned_integer" then
    return M.parse_number_literal(vim.treesitter.get_node_text(node, bufnr))
  elseif ntype == "identifier" then
    local name = vim.treesitter.get_node_text(node, bufnr)
    local env_val = lookup_env(env, name)
    if env_val then
      return env_val
    end
    local cval = CONSTANTS[name]
    if cval ~= nil then
      return ok_val(to_f32(cval), false)
    end
    return err_val("unknown identifier: " .. name)
  elseif ntype == "parenthesized_expression" then
    for child in node:iter_children() do
      if child:named() then
        return eval_node_impl(child, bufnr, env)
      end
    end
    return err_val("empty parenthesized expression")
  elseif ntype == "unary_expression" then
    local arg = node:field("argument")[1]
    if not arg then
      for child in node:iter_children() do
        if child:named() then
          arg = child
          break
        end
      end
    end
    if not arg then
      return err_val("unary_expression missing argument")
    end
    local op = find_unary_op(node, arg, bufnr)
    local arg_res = eval_node_impl(arg, bufnr, env)
    if not arg_res.ok then
      return arg_res
    end
    return apply_unary(op, arg_res)
  elseif ntype == "binary_expression" then
    local left = node:field("left")[1]
    local right = node:field("right")[1]
    if not left or not right then
      return err_val("binary_expression missing operand")
    end
    local op = find_binary_op(node, left, right, bufnr)
    local lres = eval_node_impl(left, bufnr, env)
    if not lres.ok then
      return lres
    end
    local rres = eval_node_impl(right, bufnr, env)
    if not rres.ok then
      return rres
    end
    return apply_binary(op, lres, rres)
  elseif ntype == "field_expression" then
    local full_txt = vim.treesitter.get_node_text(node, bufnr)
    local env_val = lookup_env(env, full_txt)
    if env_val then
      return env_val
    end
    local arg = node:field("argument")[1]
    local fld = node:field("field")[1]
    if not arg or not fld then
      return err_val("field_expression missing argument or field")
    end
    local arg_res = eval_node_impl(arg, bufnr, env)
    if not arg_res.ok then
      return arg_res
    end
    return apply_swizzle(arg_res, vim.treesitter.get_node_text(fld, bufnr))
  elseif ntype == "call_expression" then
    local fn_node = node:field("function")[1]
    local args_node = node:field("arguments")[1]
    if not fn_node or not args_node then
      return err_val("call_expression missing function or arguments")
    end
    local fn_name = vim.treesitter.get_node_text(fn_node, bufnr)
    local arg_results = {}
    for child in args_node:iter_children() do
      if child:named() then
        local ctype = child:type()
        if ctype == "ERROR" or ctype == "MISSING" then
          return err_val("syntax error in call arguments")
        elseif ctype ~= "comment" then
          local r = eval_node_impl(child, bufnr, env)
          if not r.ok then
            return r
          end
          table.insert(arg_results, r)
        end
      end
    end
    return eval_call(fn_name, arg_results)
  elseif ntype == "preproc_arg" then
    return M.eval_text(vim.treesitter.get_node_text(node, bufnr), env)
  end

  return err_val("unsupported node type: " .. ntype)
end

---@param node TSNode
---@param bufnr integer
---@return { ok: boolean, value: number|number[]|nil, is_int: boolean, reason: string? }
function M.eval_node(node, bufnr)
  return eval_node_impl(node, bufnr, nil)
end

---@param node TSNode
---@param bufnr integer
---@param env table|nil
---@return { ok: boolean, value: number|number[]|nil, is_int: boolean, reason: string? }
function M.eval_node_with_env(node, bufnr, env)
  return eval_node_impl(node, bufnr, env)
end

---在一维区间 [min_x, max_x] 上按指定步数采样表达式，返回 number[]。
---@param expr_node_or_str TSNode|string
---@param bufnr integer|nil
---@param var_name string
---@param min_x number|nil
---@param max_x number|nil
---@param steps integer|nil
---@return number[]
function M.sample_1d(expr_node_or_str, bufnr, var_name, min_x, max_x, steps)
  min_x = min_x or 0.0
  max_x = max_x or 1.0
  steps = math.max(1, steps or 48)
  local out = {}
  local is_str = type(expr_node_or_str) == "string"
  if not is_str then
    bufnr = (bufnr == nil or bufnr == 0) and vim.api.nvim_get_current_buf() or bufnr
  end

  for i = 1, steps do
    local t = steps > 1 and ((i - 1) / (steps - 1)) or 0.0
    local x = min_x + (max_x - min_x) * t
    local env = {
      [var_name] = { value = x, is_int = false },
    }
    local res = is_str and M.eval_text(expr_node_or_str, env) or M.eval_node_with_env(expr_node_or_str, bufnr, env)
    if res.ok and res.value ~= nil then
      local v = type(res.value) == "table" and res.value[1] or res.value
      if type(v) == "number" then
        table.insert(out, v)
      end
    end
  end
  return out
end

-- ---------------------------------------------------------------------------
-- M4 标量区间推导（eval_interval / eval_text_interval）
-- ---------------------------------------------------------------------------

local function ok_iv(lo, hi, exact, from_semantic_vec)
  if not is_finite(lo) or not is_finite(hi) then
    return { ok = false, lo = nil, hi = nil, exact = false, reason = "non-finite interval" }
  end
  if lo > hi then
    lo, hi = hi, lo
  end
  return {
    ok = true,
    lo = lo,
    hi = hi,
    exact = (exact == true and lo == hi),
    from_semantic_vec = from_semantic_vec == true,
  }
end

local function err_iv(reason)
  return { ok = false, lo = nil, hi = nil, exact = false, reason = reason }
end

local function finalize_iv(res)
  if not res then
    return err_iv("nil interval result")
  end
  if not res.ok then
    return err_iv(res.reason)
  end
  if res.is_vec then
    return err_iv("expected scalar interval")
  end
  return {
    ok = true,
    lo = res.lo,
    hi = res.hi,
    exact = res.exact == true and res.lo == res.hi,
    reason = nil,
  }
end

local function lookup_interval_env(env, name)
  if type(env) ~= "table" or type(name) ~= "string" then
    return nil
  end
  local entry = env[name]
  if entry == nil then
    return nil
  end
  if type(entry) == "number" then
    return ok_iv(entry, entry, true)
  elseif type(entry) == "table" then
    if entry.lo ~= nil and entry.hi ~= nil then
      if type(entry.lo) ~= "number" or type(entry.hi) ~= "number" then
        return err_iv("invalid interval in env: " .. name)
      end
      return ok_iv(entry.lo, entry.hi, entry.exact == true and entry.lo == entry.hi)
    elseif entry.value ~= nil then
      if type(entry.value) == "number" then
        return ok_iv(entry.value, entry.value, true)
      elseif type(entry.value) == "table" then
        local comps = {}
        for i = 1, #entry.value do
          local v = entry.value[i]
          comps[i] = type(v) == "number" and ok_iv(v, v, true) or err_iv("non-numeric component")
        end
        return { ok = true, is_vec = true, comps = comps }
      end
    elseif #entry > 0 then
      local comps = {}
      for i = 1, #entry do
        local v = entry[i]
        if type(v) == "number" then
          comps[i] = ok_iv(v, v, true)
        elseif type(v) == "table" and type(v.lo) == "number" and type(v.hi) == "number" then
          comps[i] = ok_iv(v.lo, v.hi, false)
        else
          comps[i] = err_iv("non-numeric component")
        end
      end
      return { ok = true, is_vec = true, comps = comps }
    end
  end
  return err_iv("invalid env entry: " .. name)
end

local function resolve_interval_ident(name, env)
  local env_res = lookup_interval_env(env, name)
  if env_res ~= nil then
    return env_res
  end
  local cval = CONSTANTS[name]
  if cval ~= nil then
    return ok_iv(to_f32(cval), to_f32(cval), true)
  end
  local siv = semantics.interval_for(name)
  if siv then
    local lower = name:lower()
    local is_vec_semantic = lower == "uv" or lower:match("^uv%d+$") ~= nil or lower:match("^texcoord") ~= nil
    return ok_iv(siv.lo, siv.hi, false, is_vec_semantic)
  end
  return err_iv("unknown identifier: " .. name)
end

local function iv_swizzle(arg, field)
  if type(field) ~= "string" or #field < 1 or #field > 4 then
    return err_iv("invalid swizzle: " .. tostring(field))
  end
  if not arg.is_vec then
    if arg.from_semantic_vec then
      local comps = {}
      for i = 1, #field do
        local idx = SWIZZLE_MAP[field:sub(i, i)]
        if not idx then
          return err_iv("invalid swizzle: " .. field)
        end
        comps[i] = ok_iv(arg.lo, arg.hi, false, false)
      end
      if #comps == 1 then
        return comps[1]
      end
      return { ok = true, is_vec = true, comps = comps }
    end
    local idx = SWIZZLE_MAP[field]
    if idx == 1 then
      return arg
    end
    return err_iv("invalid scalar swizzle: " .. field)
  end
  local comps = {}
  for i = 1, #field do
    local idx = SWIZZLE_MAP[field:sub(i, i)]
    if not idx or idx > #arg.comps then
      return err_iv("swizzle out of range: " .. field)
    end
    local comp = arg.comps[idx]
    if not comp or not comp.ok then
      return comp or err_iv("invalid component in swizzle: " .. field)
    end
    comps[i] = comp
  end
  if #comps == 1 then
    return comps[1]
  end
  return { ok = true, is_vec = true, comps = comps }
end

local function eval_interval_unary(op, arg)
  if arg.is_vec then
    return err_iv("expected scalar operand for unary " .. tostring(op))
  end
  if op == "+" then
    return arg
  elseif op == "-" then
    return ok_iv(-arg.hi, -arg.lo, arg.exact)
  end
  return err_iv("unsupported unary operator: " .. tostring(op))
end

local function eval_interval_binary(op, lhs, rhs)
  if lhs.is_vec or rhs.is_vec then
    return err_iv("expected scalar operands for binary " .. tostring(op))
  end
  local res = semantics.interval_binary(op, lhs, rhs)
  if not res then
    if op == "/" then
      return err_iv("division by interval containing zero")
    end
    return err_iv("unsupported or invalid binary op: " .. tostring(op))
  end
  return ok_iv(res.lo, res.hi, lhs.exact and rhs.exact)
end

local function eval_interval_call(fn_name, args)
  local ctor = VECTOR_CTORS[fn_name]
  if ctor then
    local flat = {}
    for _, a in ipairs(args) do
      if a.is_vec then
        for _, c in ipairs(a.comps) do
          table.insert(flat, c)
        end
      else
        table.insert(flat, a)
      end
    end
    if #flat == 1 and ctor.width > 1 then
      local s = flat[1]
      for i = 2, ctor.width do
        flat[i] = s
      end
    end
    if #flat ~= ctor.width then
      return err_iv("constructor component count mismatch")
    end
    return { ok = true, is_vec = true, comps = flat }
  end

  local cast_is_int = SCALAR_CASTS[fn_name]
  if cast_is_int ~= nil then
    if #args ~= 1 or args[1].is_vec then
      return err_iv("scalar cast expects 1 scalar argument")
    end
    local a = args[1]
    if cast_is_int then
      if a.exact then
        local v = trunc_zero(a.lo)
        return ok_iv(v, v, true)
      end
      return ok_iv(trunc_zero(a.lo), trunc_zero(a.hi), false)
    end
    return a
  end

  if fn_name == "step" then
    if #args ~= 2 or args[1].is_vec or args[2].is_vec then
      return err_iv("step expects 2 scalar arguments")
    end
    local edge, x = args[1], args[2]
    if edge.exact and x.exact then
      local v = x.lo < edge.lo and 0.0 or 1.0
      return ok_iv(v, v, true)
    end
    return ok_iv(0, 1, false)
  end

  if fn_name == "clamp" then
    if #args ~= 3 or args[1].is_vec or args[2].is_vec or args[3].is_vec then
      return err_iv("clamp expects 3 scalar arguments")
    end
    local x, lo_b, hi_b = args[1], args[2], args[3]
    if lo_b.exact and hi_b.exact then
      if lo_b.lo > hi_b.lo then
        return err_iv("clamp lo > hi")
      end
      local nlo = math.max(lo_b.lo, math.min(hi_b.lo, x.lo))
      local nhi = math.max(lo_b.lo, math.min(hi_b.lo, x.hi))
      return ok_iv(nlo, nhi, x.exact)
    end
    local m1 = semantics.interval_binary("max", x, lo_b)
    local m2 = m1 and semantics.interval_binary("min", m1, hi_b)
    if not m2 then
      return err_iv("clamp interval failed")
    end
    return ok_iv(m2.lo, m2.hi, false)
  end

  if fn_name == "lerp" or fn_name == "mix" then
    if #args ~= 3 or args[1].is_vec or args[2].is_vec or args[3].is_vec then
      return err_iv(fn_name .. " expects 3 scalar arguments")
    end
    local a, b, t = args[1], args[2], args[3]
    if a.exact and b.exact and t.exact then
      local v = TERNARY_MATH[fn_name](a.lo, b.lo, t.lo)
      return ok_iv(v, v, true)
    end
    -- 线性插值在 [a.lo,a.hi]x[b.lo,b.hi]x[t.lo,t.hi] 的极值必在 8 个角点取得
    local min_v, max_v = math.huge, -math.huge
    for _, av in ipairs({ a.lo, a.hi }) do
      for _, bv in ipairs({ b.lo, b.hi }) do
        for _, tv in ipairs({ t.lo, t.hi }) do
          local v = av + (bv - av) * tv
          if not is_finite(v) then
            return err_iv("non-finite lerp result")
          end
          if v < min_v then
            min_v = v
          end
          if v > max_v then
            max_v = v
          end
        end
      end
    end
    return ok_iv(min_v, max_v, false)
  end

  if fn_name == "smoothstep" then
    if #args ~= 3 or args[1].is_vec or args[2].is_vec or args[3].is_vec then
      return err_iv("smoothstep expects 3 scalar arguments")
    end
    local e0, e1, x = args[1], args[2], args[3]
    if e0.exact and e1.exact and x.exact then
      local v, errmsg = TERNARY_MATH.smoothstep(e0.lo, e1.lo, x.lo)
      if not v then
        return err_iv(errmsg)
      end
      return ok_iv(v, v, true)
    end
    return ok_iv(0, 1, false)
  end

  if #args == 2 and (fn_name == "min" or fn_name == "max" or fn_name == "pow") then
    if args[1].is_vec or args[2].is_vec then
      return err_iv(fn_name .. " expects scalar arguments")
    end
    local res = semantics.interval_binary(fn_name, args[1], args[2])
    if not res then
      return err_iv("interval_binary failed for " .. fn_name)
    end
    return ok_iv(res.lo, res.hi, args[1].exact and args[2].exact)
  end

  if #args == 1 then
    if args[1].is_vec then
      return err_iv(fn_name .. " expects scalar argument")
    end
    local a = args[1]
    if a.exact and UNARY_MATH[fn_name] then
      local v, errmsg = UNARY_MATH[fn_name](a.lo)
      if not v then
        return err_iv(errmsg or ("domain error in " .. fn_name))
      end
      return ok_iv(to_f32(v), to_f32(v), true)
    end
    local res = semantics.interval_unary(fn_name, a)
    if res then
      return ok_iv(res.lo, res.hi, false)
    end
  end

  return err_iv("unsupported function in interval: " .. tostring(fn_name))
end

local function parse_interval_tokens(tokens, env)
  local pos = 1
  local function peek()
    return tokens[pos]
  end
  local function consume()
    local t = tokens[pos]
    pos = pos + 1
    return t
  end

  local parse_expr

  local function parse_primary()
    local t = peek()
    if not t then
      return err_iv("unexpected end of expression")
    end
    if t.kind == "number" then
      consume()
      local r = M.parse_number_literal(t.text)
      if not r.ok then
        return err_iv(r.reason)
      end
      return ok_iv(r.value, r.value, true)
    elseif t.kind == "ident" then
      consume()
      local nxt = peek()
      if nxt and nxt.kind == "(" then
        consume()
        local arg_results = {}
        if peek() and peek().kind ~= ")" then
          while true do
            local ar = parse_expr()
            if not ar.ok then
              return ar
            end
            table.insert(arg_results, ar)
            if peek() and peek().kind == "," then
              consume()
            else
              break
            end
          end
        end
        if not peek() or peek().kind ~= ")" then
          return err_iv("expected ')'")
        end
        consume()
        return eval_interval_call(t.text, arg_results)
      end
      return resolve_interval_ident(t.text, env)
    elseif t.kind == "(" then
      consume()
      local r = parse_expr()
      if not r.ok then
        return r
      end
      if not peek() or peek().kind ~= ")" then
        return err_iv("expected ')'")
      end
      consume()
      return r
    end
    return err_iv("unexpected token: " .. tostring(t.text))
  end

  local function parse_postfix()
    local cur = peek()
    local next_tok = tokens[pos + 1]
    local third_tok = tokens[pos + 2]
    if cur and cur.kind == "ident" and next_tok and next_tok.kind == "." and third_tok and third_tok.kind == "ident" then
      local dotted = cur.text .. "." .. third_tok.text
      local dotted_val = lookup_interval_env(env, dotted)
      if dotted_val ~= nil then
        consume()
        consume()
        consume()
        return dotted_val
      end
    end
    local r = parse_primary()
    if not r.ok then
      if cur and cur.kind == "ident" and next_tok and next_tok.kind == "." and third_tok and third_tok.kind == "ident" then
        local fld_iv = semantics.interval_for(third_tok.text)
        if fld_iv then
          consume()
          consume()
          consume()
          local lower = third_tok.text:lower()
          local is_vec_sem = lower == "uv" or lower:match("^uv%d+$") ~= nil or lower:match("^texcoord") ~= nil
          r = ok_iv(fld_iv.lo, fld_iv.hi, false, is_vec_sem)
        else
          return r
        end
      else
        return r
      end
    end
    while peek() and peek().kind == "." do
      consume()
      local ft = peek()
      if not ft or ft.kind ~= "ident" then
        return err_iv("expected field name after '.'")
      end
      consume()
      r = iv_swizzle(r, ft.text)
      if not r.ok then
        return r
      end
    end
    return r
  end

  local function parse_unary()
    local t = peek()
    if t and (t.kind == "+" or t.kind == "-") then
      consume()
      local r = parse_unary()
      if not r.ok then
        return r
      end
      return eval_interval_unary(t.kind, r)
    end
    return parse_postfix()
  end

  local function parse_mul()
    local r = parse_unary()
    if not r.ok then
      return r
    end
    while peek() and (peek().kind == "*" or peek().kind == "/") do
      local op = consume().kind
      local rr = parse_unary()
      if not rr.ok then
        return rr
      end
      r = eval_interval_binary(op, r, rr)
      if not r.ok then
        return r
      end
    end
    return r
  end

  local function parse_add()
    local r = parse_mul()
    if not r.ok then
      return r
    end
    while peek() and (peek().kind == "+" or peek().kind == "-") do
      local op = consume().kind
      local rr = parse_mul()
      if not rr.ok then
        return rr
      end
      r = eval_interval_binary(op, r, rr)
      if not r.ok then
        return r
      end
    end
    return r
  end

  parse_expr = parse_add

  local r = parse_expr()
  if not r.ok then
    return r
  end
  if pos <= #tokens then
    return err_iv("unexpected trailing token: " .. tokens[pos].text)
  end
  return r
end

local function eval_interval_node_impl(node, bufnr, env)
  if not node then
    return err_iv("nil node")
  end
  bufnr = (bufnr == nil or bufnr == 0) and vim.api.nvim_get_current_buf() or bufnr
  local ntype = node:type()

  if ntype == "number_literal" or ntype == "float" or ntype == "signed_integer" or ntype == "unsigned_integer" then
    local r = M.parse_number_literal(vim.treesitter.get_node_text(node, bufnr))
    if not r.ok then
      return err_iv(r.reason)
    end
    return ok_iv(r.value, r.value, true)
  elseif ntype == "identifier" then
    return resolve_interval_ident(vim.treesitter.get_node_text(node, bufnr), env)
  elseif ntype == "parenthesized_expression" then
    for child in node:iter_children() do
      if child:named() then
        return eval_interval_node_impl(child, bufnr, env)
      end
    end
    return err_iv("empty parenthesized expression")
  elseif ntype == "unary_expression" then
    local arg = node:field("argument")[1]
    if not arg then
      for child in node:iter_children() do
        if child:named() then
          arg = child
          break
        end
      end
    end
    if not arg then
      return err_iv("unary_expression missing argument")
    end
    local op = find_unary_op(node, arg, bufnr)
    local arg_res = eval_interval_node_impl(arg, bufnr, env)
    if not arg_res.ok then
      return arg_res
    end
    return eval_interval_unary(op, arg_res)
  elseif ntype == "binary_expression" then
    local left = node:field("left")[1]
    local right = node:field("right")[1]
    if not left or not right then
      return err_iv("binary_expression missing operand")
    end
    local op = find_binary_op(node, left, right, bufnr)
    local lres = eval_interval_node_impl(left, bufnr, env)
    if not lres.ok then
      return lres
    end
    local rres = eval_interval_node_impl(right, bufnr, env)
    if not rres.ok then
      return rres
    end
    return eval_interval_binary(op, lres, rres)
  elseif ntype == "field_expression" then
    local full_txt = vim.treesitter.get_node_text(node, bufnr)
    local env_val = lookup_interval_env(env, full_txt)
    if env_val ~= nil then
      return env_val
    end
    local arg = node:field("argument")[1]
    local fld = node:field("field")[1]
    if not arg or not fld then
      return err_iv("field_expression missing argument or field")
    end
    local fld_text = vim.treesitter.get_node_text(fld, bufnr)
    local arg_res = eval_interval_node_impl(arg, bufnr, env)
    if not arg_res.ok then
      local fld_iv = semantics.interval_for(fld_text)
      if fld_iv then
        local lower = fld_text:lower()
        local is_vec_sem = lower == "uv" or lower:match("^uv%d+$") ~= nil or lower:match("^texcoord") ~= nil
        return ok_iv(fld_iv.lo, fld_iv.hi, false, is_vec_sem)
      end
      return arg_res
    end
    return iv_swizzle(arg_res, fld_text)
  elseif ntype == "call_expression" then
    local fn_node = node:field("function")[1]
    local args_node = node:field("arguments")[1]
    if not fn_node or not args_node then
      return err_iv("call_expression missing function or arguments")
    end
    local fn_name = vim.treesitter.get_node_text(fn_node, bufnr)
    local arg_results = {}
    for child in args_node:iter_children() do
      if child:named() then
        local ctype = child:type()
        if ctype == "ERROR" or ctype == "MISSING" then
          return err_iv("syntax error in call arguments")
        elseif ctype ~= "comment" then
          local r = eval_interval_node_impl(child, bufnr, env)
          if not r.ok then
            return r
          end
          table.insert(arg_results, r)
        end
      end
    end
    return eval_interval_call(fn_name, arg_results)
  elseif ntype == "preproc_arg" then
    return M.eval_text_interval(vim.treesitter.get_node_text(node, bufnr), env)
  end

  return err_iv("unsupported node type: " .. ntype)
end

---M4 标量区间推导（AST 节点）。
---@param node TSNode
---@param bufnr integer|nil
---@param env table|nil
---@return { ok: boolean, lo: number|nil, hi: number|nil, exact: boolean, reason: string|nil }
function M.eval_interval(node, bufnr, env)
  return finalize_iv(eval_interval_node_impl(node, bufnr, env))
end

---M4 标量区间推导（文本表达式）。
---@param str string
---@param env table|nil
---@return { ok: boolean, lo: number|nil, hi: number|nil, exact: boolean, reason: string|nil }
function M.eval_text_interval(str, env)
  if type(str) ~= "string" then
    return err_iv("expected string")
  end
  local cleaned = strip_comments(str)
  local tokens, tok_err = tokenize(cleaned)
  if not tokens then
    return err_iv(tok_err)
  end
  if #tokens == 0 then
    return err_iv("empty expression")
  end
  return finalize_iv(parse_interval_tokens(tokens, env))
end

return M
