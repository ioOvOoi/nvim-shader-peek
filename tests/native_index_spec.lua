-- 原生索引（跨文件参数索引 / 引用 / 影响 / UE 虚拟 include / WGSL）的公开行为测试。
-- 本文件只通过 project.lua 的公开接口取证，不触碰内部函数。
local project = require("shader-peek.project")

local eq = assert.are.same

---创建临时项目目录树：{ [相对路径] = 内容 }
---@param files table<string, string|string[]>
---@param with_git boolean|nil
---@return string dir
local function make_project(files, with_git)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  if with_git ~= false then
    vim.fn.mkdir(dir .. "/.git", "p")
  end
  for rel, content in pairs(files) do
    local path = dir .. "/" .. rel
    vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
    local lines = type(content) == "table" and content or vim.split(content, "\n", { plain = true })
    vim.fn.writefile(lines, path)
  end
  return dir
end

local function cleanup(dir)
  vim.fn.delete(dir, "rf")
end

local function buffer_for(path, lines, ft)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(buf, path)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].filetype = ft or "hlsl"
  return buf
end

describe("shader-peek.project config", function()
  after_each(function()
    vim.g.shader_peek_index = nil
  end)

  it("reads vim.g.shader_peek_index and lets explicit opts win", function()
    vim.g.shader_peek_index = { max_files = 7, engine_shader_root = "E:/UE/Shaders" }
    local cfg = project.config({ max_files = 3 })
    eq(3, cfg.max_files)
    eq("E:/UE/Shaders", cfg.engine_shader_root)
    assert.is_true(vim.tbl_contains(cfg.filetypes, "wgsl"))
    assert.is_true(vim.tbl_contains(cfg.filetypes, "hlsl"))
  end)

  it("ignores a non-table vim.g.shader_peek_index", function()
    vim.g.shader_peek_index = "not a table"
    local cfg = project.config({})
    eq(project.defaults.max_files, cfg.max_files)
  end)
end)

describe("shader-peek.project boundary", function()
  it("finds the git root and never indexes files above it", function()
    local dir = make_project({
      ["Shaders/a.ush"] = { "#define A 1" },
    })
    local outside = dir .. "/../peek-outside-" .. tostring(vim.uv.hrtime())
    vim.fn.mkdir(outside, "p")
    vim.fn.writefile({ "#define OUTSIDE 1" }, outside .. "/b.ush")

    local root = project.project_root(dir .. "/Shaders/a.ush")
    eq(vim.fs.normalize(dir), root)

    local idx = project.build({ root = root, refresh = true })
    eq(1, #idx.files)
    assert.is_nil(idx.by_name.OUTSIDE)

    cleanup(outside)
    cleanup(dir)
  end)

  it("caps the scan at max_files and reports truncation", function()
    local dir = make_project({
      ["a.ush"] = { "#define A 1" },
      ["b.ush"] = { "#define B 1" },
      ["c.ush"] = { "#define C 1" },
    })
    local idx = project.build({ root = dir, max_files = 1, refresh = true })
    eq(1, #idx.files)
    assert.is_true(idx.truncated)
    cleanup(dir)
  end)
end)

describe("shader-peek.project declarations", function()
  it("indexes macros, consts, cbuffer members and texture parameters", function()
    local dir = make_project({
      ["Shaders/Common.ush"] = {
        "#pragma once",
        "#define RIM_POWER 2.2",
        "#define SATURATE(x) saturate(x)",
        "static const float BASE_BIAS = 0.05;",
        "cbuffer FrameCB",
        "{",
        "    float4 _Time;",
        "    float4x4 ViewMatrix : packoffset(c0);",
        "}",
        "Texture2D _RampTex;",
        "SamplerState _RampSampler;",
        "float3 ApplyRim(FVector3f normal)",
        "{",
        "    float localVar = 1.0;",
        "    return normal * localVar;",
        "}",
      },
    })
    local idx = project.build({ root = dir, refresh = true })
    local names = {}
    for _, d in ipairs(idx.decls) do
      names[d.name] = d
    end

    eq("macro", names.RIM_POWER and names.RIM_POWER.kind)
    eq("macro", names.SATURATE and names.SATURATE.kind)
    eq({ "x" }, names.SATURATE and names.SATURATE.params)
    eq("const", names.BASE_BIAS and names.BASE_BIAS.kind)
    eq("cbuffer", names.FrameCB and names.FrameCB.kind)
    eq("param", names._Time and names._Time.kind)
    eq("param", names.ViewMatrix and names.ViewMatrix.kind)
    eq("param", names._RampTex and names._RampTex.kind)
    eq("param", names._RampSampler and names._RampSampler.kind)
    assert.is_nil(names.localVar)
    cleanup(dir)
  end)

  it("accepts UE type aliases in .usf declarations", function()
    local dir = make_project({
      ["Shaders/UE.ush"] = {
        "static const FVector3f kAxis = FVector3f(0, 0, 1);",
        "FMaterialPixelParameters P;",
        "SHADER_PARAMETER(FVector3f, Direction)",
        "SHADER_PARAMETER_TEXTURE(Texture2D, Albedo)",
      },
    })
    local idx = project.build({ root = dir, refresh = true })
    local by_name = {}
    for _, d in ipairs(idx.decls) do
      by_name[d.name] = d
    end
    eq("const", by_name.kAxis and by_name.kAxis.kind)
    eq("FVector3f", by_name.kAxis and by_name.kAxis.type)
    eq("param", by_name.P and by_name.P.kind)
    eq("FVector3f", by_name.Direction and by_name.Direction.type)
    eq("param", by_name.Albedo and by_name.Albedo.kind)
    cleanup(dir)
  end)

  it("recognises WGSL bindings, module consts and struct fields", function()
    local dir = make_project({
      ["Shaders/compute.wgsl"] = {
        "@group(0) @binding(1) var<uniform> frame: FrameCB;",
        "@group(1) @binding(2) var<storage, read> samples: array<f32>;",
        "const PI2: f32 = 6.283185;",
        "override exposure: f32 = 1.0;",
        "struct FrameCB {",
        "  view: mat4x4<f32>,",
        "  time: f32,",
        "};",
        "fn main() {",
        "  let local_only = 1.0;",
        "}",
      },
    })
    local idx = project.build({ root = dir, refresh = true })
    local by_name = {}
    for _, d in ipairs(idx.decls) do
      by_name[d.name] = d
    end

    eq("wgsl_binding", by_name.frame and by_name.frame.kind)
    eq(0, by_name.frame and by_name.frame.group)
    eq(1, by_name.frame and by_name.frame.binding)
    eq(1, by_name.samples and by_name.samples.group)
    eq(2, by_name.samples and by_name.samples.binding)
    eq("const", by_name.PI2 and by_name.PI2.kind)
    eq("override", by_name.exposure and by_name.exposure.kind)
    eq("struct", by_name.FrameCB and by_name.FrameCB.kind)
    eq("field", by_name.view and by_name.view.kind)
    eq("field", by_name.time and by_name.time.kind)
    assert.is_nil(by_name.local_only)
    cleanup(dir)
  end)
end)

describe("project navigation and dependencies", function()
  it("resolves virtual includes, transitive impact and token references", function()
    local dir = make_project({
      ["Shaders/Common.ush"] = { "#define POWER 2", "// POWER", 'float x = POWER;' },
      ["Shaders/Mid.ush"] = { '#include "/Project/Common.ush"', "float y = POWER;" },
      ["Shaders/Main.usf"] = { '#include "Mid.ush"', 'float z = POWER; // POWER', 'float w = POWERFUL;' },
      ["Shaders/Other.usf"] = { '// #include "Common.ush"', 'float s = 1;' },
    })
    local idx = project.build({ root = dir, include_mappings = { ["/Project"] = "Shaders" } })
    local common = vim.fs.normalize(dir .. "/Shaders/Common.ush")
    eq({ vim.fs.normalize(dir .. "/Shaders/Main.usf"), vim.fs.normalize(dir .. "/Shaders/Mid.ush") }, project.impact(idx, common))
    local refs = project.references(idx, "POWER")
    eq(4, #refs)
    cleanup(dir)
  end)

  it("uses unsaved loaded buffers and registers working quickfix commands", function()
    local dir = make_project({ ["a.ush"] = { "#define VALUE 1" }, ["b.usf"] = { "float x = VALUE;" } })
    local buf = buffer_for(dir .. "/b.usf", { "float x = VALUE + VALUE;" })
    vim.api.nvim_set_current_buf(buf)
    project.register({ root = dir })
    vim.cmd("ShaderPeekReferences VALUE")
    eq(3, #vim.fn.getqflist())
    vim.cmd("cclose")
    vim.cmd("ShaderPeekIndex")
    assert.is_true(#vim.fn.getqflist() >= 1)
    vim.cmd("cclose")
    vim.api.nvim_buf_delete(buf, { force = true })
    cleanup(dir)
  end)
end)
