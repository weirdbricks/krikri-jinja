module KrikriJinja
  # Decimal-string big-int helpers shared by pow and add overflow paths.
  # Wide multiplication, floor division and exponentiation compute on
  # Crystal's BigInt and convert back to the canonical decimal string the
  # engine passes around; big_add stays a decimal-string walk and big_cmp
  # the cheap lexical compare, and big_mul keeps an Int64 fast path for
  # inputs whose product cannot overflow it.
  def self.big_pow(base : Int64, exp : Int64) : String
    big_pow_str(base.to_s, exp)
  end

  def self.big_add(a : String, b : String) : String
    na = a.starts_with?('-')
    nb = b.starts_with?('-')
    da = a.lstrip('-')
    db = b.lstrip('-')
    if na == nb
      sum = [] of Int32
      i = da.size - 1
      j = db.size - 1
      carry = 0
      while i >= 0 || j >= 0 || carry > 0
        t = carry
        t += da[i].to_i if i >= 0
        t += db[j].to_i if j >= 0
        sum << t % 10
        carry = t // 10
        i -= 1
        j -= 1
      end
      mag = sum.reverse.join
      mag = mag.sub(/\A0+(?=\d)/, "")
      na ? "-#{mag}" : mag
    else
      neg = big_cmp(da, db) < 0
      mag = big_sub_magnitudes(neg ? db : da, neg ? da : db)
      (neg ^ na) ? "-#{mag}" : mag
    end
  end

  def self.big_cmp(a : String, b : String) : Int32
    return a.size <=> b.size unless a.size == b.size
    a <=> b
  end

  # Product of two decimal strings. While the magnitudes together hold at
  # most 18 digits the product stays inside Int64, so the fast path
  # answers without a BigInt allocation; wider inputs go to BigInt.
  def self.big_mul(a : String, b : String) : String
    da = a.lstrip('-')
    db = b.lstrip('-')
    if da.size + db.size <= 18
      product = da.to_i64 * db.to_i64
      return "0" if product.zero?
      mag = product.abs.to_s
      neg = a.starts_with?('-') ^ b.starts_with?('-')
      return neg ? "-#{mag}" : mag
    end
    (BigInt.new(a) * BigInt.new(b)).to_s
  end

  def self.norm_decimal(s : String) : AnyV
    BigIntValue.parse(s)
  end

  # Unsigned subtraction of decimal strings, *a* >= *b*: the borrow loop
  # big_add's mixed-sign path uses.
  private def self.big_sub_magnitudes(a : String, b : String) : String
    diff = [] of Int32
    i = a.size - 1
    j = b.size - 1
    borrow = 0
    while i >= 0
      t = a[i].to_i - borrow
      t -= b[j].to_i if j >= 0
      if t < 0
        t += 10
        borrow = 1
      else
        borrow = 0
      end
      diff << t
      i -= 1
      j -= 1
    end
    mag = diff.reverse.join.sub(/\A0+(?=\d)/, "")
    mag.empty? ? "0" : mag
  end

  # Python floor quotient/remainder of two decimal strings. The callers
  # raise CPython's zero wording before reaching here; the guard keeps an
  # unguarded caller from an internal DivisionByZeroError.
  def self.big_divmod(a : String, b : String) : Tuple(String, String)
    divisor = BigInt.new(b)
    raise TemplateError.new("integer division or modulo by zero", 0) if divisor.zero?
    quotient, remainder = BigInt.new(a).unsafe_floored_divmod(divisor)
    {quotient.to_s, remainder.to_s}
  end

  # *base* raised to *exp* as a decimal string. A non-positive exponent
  # answers "1", the value the old squaring loop produced for it.
  def self.big_pow_str(base : String, exp : Int64) : String
    return "1" if exp <= 0
    (BigInt.new(base) ** exp).to_s
  end
end
