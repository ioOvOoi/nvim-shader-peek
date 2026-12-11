(call_expression) @call

(binary_expression) @binary

(unary_expression) @unary

(field_expression) @field

(preproc_def
  name: (identifier) @macro_name
  value: (preproc_arg) @macro_value) @macro

(number_literal) @number
