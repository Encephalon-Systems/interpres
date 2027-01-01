--  JavaScript's Number type (ECMA-262 6.1.6.1) on IEEE 754 binary64 bit
--  patterns: classification, comparison, the integer conversions, the
--  remainder, and the text of a number (Number::toString), in SPARK on the
--  bits alone, so they are proved. Addition, subtraction, multiplication
--  and division are the machine's own, round to nearest, ties to even:
--  their bodies are outside SPARK (SPARK's model of floating point has no
--  infinities or NaN) and are tested against V8 instead.
with Interfaces; use Interfaces;
with Interpres.Numbers; use Interpres.Numbers;

package Interpres.Doubles with SPARK_Mode is

   Sign_Bit      : constant Double_Bits := 16#8000_0000_0000_0000#;
   Exponent_Bits : constant Double_Bits := 16#7FF0_0000_0000_0000#;
   Fraction_Bits : constant Double_Bits := 16#000F_FFFF_FFFF_FFFF#;

   Zero              : constant Double_Bits := 0;
   Negative_Zero     : constant Double_Bits := Sign_Bit;
   One               : constant Double_Bits := 16#3FF0_0000_0000_0000#;
   NaN               : constant Double_Bits := 16#7FF8_0000_0000_0000#;
   Infinity          : constant Double_Bits := Positive_Infinity;
   Negative_Infinity : constant Double_Bits := 16#FFF0_0000_0000_0000#;

   function Is_NaN (X : Double_Bits) return Boolean is
     ((X and Exponent_Bits) = Exponent_Bits and then (X and Fraction_Bits) /= 0);
   function Is_Infinite (X : Double_Bits) return Boolean is
     ((X and not Sign_Bit) = Exponent_Bits);
   function Is_Finite (X : Double_Bits) return Boolean is
     ((X and Exponent_Bits) /= Exponent_Bits);
   function Is_Zero (X : Double_Bits) return Boolean is
     ((X and not Sign_Bit) = 0);
   function Is_Negative (X : Double_Bits) return Boolean is
     ((X and Sign_Bit) /= 0);

   function Negate (X : Double_Bits) return Double_Bits is (X xor Sign_Bit);
   function Absolute (X : Double_Bits) return Double_Bits is (X and not Sign_Bit);

   --  The order of the numbers as unsigned keys: every non-NaN X and Y
   --  have Key (X) < Key (Y) exactly when X < Y, with -0 and +0 one key.
   function Key (X : Double_Bits) return Unsigned_64 is
     (if Is_Zero (X) then Sign_Bit
      elsif Is_Negative (X) then not X
      else X or Sign_Bit)
   with Pre => not Is_NaN (X);

   --  6.1.6.1.12 Number::lessThan, as a Boolean: false when either is NaN
   --  (where the specification says undefined, which every operator reads
   --  as false).
   function Less (X, Y : Double_Bits) return Boolean is
     (not Is_NaN (X) and then not Is_NaN (Y) and then Key (X) < Key (Y));

   --  6.1.6.1.13 Number::equal: NaN equals nothing, -0 equals +0.
   function Equal (X, Y : Double_Bits) return Boolean is
     (not Is_NaN (X) and then not Is_NaN (Y) and then (X = Y or else (Is_Zero (X) and then Is_Zero (Y))));

   --  6.1.6.1.14 Number::sameValue: NaN is itself, -0 is not +0.
   function Same_Value (X, Y : Double_Bits) return Boolean is
     ((Is_NaN (X) and then Is_NaN (Y)) or else (not Is_NaN (X) and then X = Y));

   --  6.1.6.1.15 Number::sameValueZero: NaN is itself, -0 is +0.
   function Same_Value_Zero (X, Y : Double_Bits) return Boolean is
     ((Is_NaN (X) and then Is_NaN (Y)) or else Equal (X, Y));

   --  The machine's arithmetic (not proved).
   function Add (X, Y : Double_Bits) return Double_Bits;
   function Subtract (X, Y : Double_Bits) return Double_Bits;
   function Multiply (X, Y : Double_Bits) return Double_Bits;
   function Divide (X, Y : Double_Bits) return Double_Bits;
   function Power (X, Y : Double_Bits) return Double_Bits;   --  6.1.6.1.3 Number::exponentiate

   --  6.1.6.1.6 Number::remainder: the sign of the dividend, the truncated
   --  quotient, exactly (the result is always representable).
   function Remainder (X, Y : Double_Bits) return Double_Bits;

   --  The integer I, exactly when |I| <= 2**53, else rounded to nearest.
   function From_Integer (I : Long_Long_Integer) return Double_Bits;

   --  X as an integer: Valid when X is finite and |X| < 2**63; truncated
   --  toward zero.
   procedure To_Integer (X : Double_Bits; I : out Long_Long_Integer; Valid : out Boolean);

   --  7.1.6 ToInt32 and 7.1.7 ToUint32: NaN and the infinities are 0, else
   --  the integer toward zero, modulo 2**32.
   function To_Uint32 (X : Double_Bits) return Unsigned_32;
   function To_Int32 (X : Double_Bits) return Integer_32 is
     (if To_Uint32 (X) >= 2**31 then Integer_32 (Long_Long_Integer (To_Uint32 (X)) - 2**32)
      else Integer_32 (To_Uint32 (X)));
   function From_Int32 (I : Integer_32) return Double_Bits is (From_Integer (Long_Long_Integer (I)));
   function From_Uint32 (U : Unsigned_32) return Double_Bits is (From_Integer (Long_Long_Integer (U)));

   --  6.1.6.1.20 Number::toString (X, 10): the shortest digits that read
   --  back as X (ties to even), in the specification's layout. At most 25
   --  characters ("-1.2345678901234567e-308").
   Max_Image : constant := 25;
   procedure Image (X : Double_Bits; S : out String; Last : out Natural)
   with Pre  => S'First = 1 and then S'Length >= Max_Image,
        Post => Last in 1 .. Max_Image;

end Interpres.Doubles;
