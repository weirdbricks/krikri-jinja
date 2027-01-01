module KrikriJinja
  # C libm binding shared by the evaluator's float modulo/floor-division
  # paths and the numeric tests (even/odd/divisibleby); the single
  # declaration of fmod for the whole engine.
  @[Link("m")]
  lib PyLibM
    fun fmod(x : Float64, y : Float64) : Float64
  end

  # Python's integer `%`: floor semantics with the divisor-sign remainder
  # adjustment and CPython's ZeroDivisionError wording.
  def self.py_mod_int(x : Int64, y : Int64) : Int64
    raise TemplateError.new("integer modulo by zero", 0) if y == 0
    r = x % y
    r = r + y.abs if r != 0 && (r < 0) != (y < 0)
    r
  end

  # Python's float `%`: C fmod corrected toward the divisor's sign; a zero
  # remainder is normalized to +0.0.
  def self.py_mod_float(x : Float64, y : Float64) : Float64
    raise TemplateError.new("float modulo by zero", 0) if y == 0.0
    r = PyLibM.fmod(x, y)
    r = r + y if r != 0 && (r < 0) != (y < 0)
    r = 0.0 if r == 0
    r
  end

  # Decimal string for int-valued operands: Int64s and BigIntValues.
  def self.big_decimal_string(v : AnyV) : String?
    v.as?(Int64).try(&.to_s) || v.as?(BigIntValue).try(&.value)
  end

  # Big-int `%` over decimal strings, shared by the evaluator's modulo and
  # the numeric tests; the zero check keeps CPython's int wording.
  def self.py_mod_int_str(s1 : String, s2 : String) : Int64 | BigIntValue
    raise TemplateError.new("integer modulo by zero", 0) if s2 == "0" || s2 == "-0"
    _, r = KrikriJinja.big_divmod(s1, s2)
    KrikriJinja.norm_decimal(r)
  end
end
