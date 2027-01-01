--  The values of numeric literals (ECMA-262 12.9.3): the mathematical
--  value of the digits, rounded to the nearest double, ties to even
--  (6.1.6.1, "the Number value for x"), exactly, for any literal: the
--  digits are read into a big integer, and only the final step rounds.
--
--  A Number is held as its IEEE 754 binary64 bit pattern: SPARK's model
--  of floating point has no infinities or NaN, which JavaScript's numbers
--  need, and on bits every step here is integer arithmetic.
with Interfaces;
with Interpres.Lexer; use Interpres.Lexer;

package Interpres.Numbers with SPARK_Mode is

   subtype Double_Bits is Interfaces.Unsigned_64;

   Positive_Infinity : constant Double_Bits := 16#7FF0_0000_0000_0000#;

   type Number_Status is
     (Ok,
      Big_Int,       --  an integer with the n suffix: a BigInt, its value not a Number
      Bad_Literal);  --  cannot be for a token the lexer gave as Numeric

   --  The Number value of the literal S (First .. Last). Legacy is set
   --  for a legacy octal (017) or a decimal with a leading zero (08),
   --  which strict code refuses.
   procedure Numeric_Value
     (S      : Text;
      First  : Positive;
      Last   : Positive;
      Value  : out Double_Bits;
      Legacy : out Boolean;
      Result : out Number_Status)
   with Pre => First <= Last and then Last <= S'Last;

end Interpres.Numbers;
