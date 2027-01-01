--  Arbitrary-precision integers for BigInt (6.1.6.2): a sign and a
--  magnitude of 32-bit limbs, least significant first, with no leading
--  zero limb (zero has none, and is never negative).
with Interfaces; use Interfaces;
with Interpres.UTF16; use Interpres.UTF16;

package Interpres.Bignum with SPARK_Mode => Off is

   type Mag is array (Positive range <>) of Unsigned_32;

   type Big (Len : Natural) is record
      Neg : Boolean := False;
      M   : Mag (1 .. Len);
   end record;

   Zero : constant Big := (Len => 0, Neg => False, M => []);

   function Make (I : Long_Long_Integer) return Big;
   --  D must be finite and integral.
   function From_Double (D : Long_Float) return Big;
   --  Correctly rounded (ties to even); too large is infinite.
   function To_Double (B : Big) return Long_Float;

   function Is_Zero (B : Big) return Boolean is (B.Len = 0);

   --  -1, 0 or 1.
   function Compare (A, B : Big) return Integer;
   --  A against the finite D: -1, 0 or 1.
   function Compare (A : Big; D : Long_Float) return Integer;

   function "-" (A : Big) return Big;
   function "+" (A, B : Big) return Big;
   function "-" (A, B : Big) return Big;
   function "*" (A, B : Big) return Big;
   --  Truncating division and its remainder (B not zero).
   function Quot (A, B : Big) return Big;
   function Remainder (A, B : Big) return Big;
   --  A ** E, E not negative and small enough to be computed.
   function Power (A : Big; E : Natural) return Big;
   --  A * 2 ** N; a negative N shifts right, rounding toward minus infinity.
   function Shift (A : Big; N : Long_Long_Integer) return Big;

   function "and" (A, B : Big) return Big;
   function "or" (A, B : Big) return Big;
   function "xor" (A, B : Big) return Big;
   function "not" (A : Big) return Big;

   --  A modulo 2 ** Bits, as unsigned or as two's complement signed.
   function As_Uint_N (Bits : Natural; A : Big) return Big;
   function As_Int_N (Bits : Natural; A : Big) return Big;

   --  The number of significant bits of the magnitude.
   function Bit_Length (A : Big) return Natural;

   --  Digits in Radix 2 .. 36, lower case, with a leading '-'.
   function Image (A : Big; Radix : Positive := 10) return String;

   --  StringToBigInt (7.1.14): trimmed, 0x/0o/0b, a sign (decimal only);
   --  empty is zero. Ok is False where it is not one.
   function Parse (S : Unit_Array; Ok : out Boolean) return Big;
   --  A literal's digits (no n, no sign), with 0x/0o/0b and underscores.
   function Literal (S : String) return Big;

   --  A hash of the value (equal values, equal hashes).
   function Hash (A : Big) return Unsigned_64;

end Interpres.Bignum;
