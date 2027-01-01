with Ada.Unchecked_Conversion;
with Ada.Numerics.Long_Elementary_Functions;
with Interpres.Lexer;

package body Interpres.Doubles with SPARK_Mode is

   Implicit : constant Unsigned_64 := 2**52;

   function Field (X : Double_Bits) return Natural is
     (Natural (Shift_Right (X and Exponent_Bits, 52)));

   ------------------------------------------------------------------------
   --  The machine's arithmetic
   ------------------------------------------------------------------------

   function To_Float is new Ada.Unchecked_Conversion (Double_Bits, Long_Float);
   function To_Bits is new Ada.Unchecked_Conversion (Long_Float, Double_Bits);

   function Add (X, Y : Double_Bits) return Double_Bits with SPARK_Mode => Off is
   begin
      return To_Bits (To_Float (X) + To_Float (Y));
   end Add;
   function Subtract (X, Y : Double_Bits) return Double_Bits with SPARK_Mode => Off is
   begin
      return To_Bits (To_Float (X) - To_Float (Y));
   end Subtract;
   function Multiply (X, Y : Double_Bits) return Double_Bits with SPARK_Mode => Off is
   begin
      return To_Bits (To_Float (X) * To_Float (Y));
   end Multiply;
   function Divide (X, Y : Double_Bits) return Double_Bits with SPARK_Mode => Off is
   begin
      return To_Bits (To_Float (X) / To_Float (Y));
   end Divide;

   --  6.1.6.1.3, with the cases the specification settles before the
   --  arithmetic: NaN exponents, a zero exponent, |base| = 1 with an
   --  infinite exponent, and the infinities and zeros (whose signs follow
   --  an odd integer exponent).
   function Power (X, Y : Double_Bits) return Double_Bits with SPARK_Mode => Off is
      use Ada.Numerics.Long_Elementary_Functions;
      function Odd_Integer (V : Double_Bits) return Boolean is
         F : constant Long_Float := To_Float (V);
      begin
         return Is_Finite (V) and then abs F < 2.0**53 and then Long_Float'Truncation (F) = F
           and then Long_Float'Remainder (F, 2.0) /= 0.0;
      end Odd_Integer;
      B : constant Long_Float := To_Float (X);
      E : constant Long_Float := To_Float (Y);
   begin
      if Is_NaN (Y) then
         return NaN;
      elsif Is_Zero (Y) then
         return One;
      elsif Is_NaN (X) then
         return NaN;
      elsif Is_Infinite (Y) then
         if abs B = 1.0 then
            return NaN;
         elsif (abs B > 1.0) = not Is_Negative (Y) then
            return Infinity;
         else
            return Zero;
         end if;
      elsif Is_Infinite (X) or else Is_Zero (X) then
         declare
            Big_Result : constant Boolean := Is_Infinite (X) = not Is_Negative (Y);
            Neg        : constant Boolean := Is_Negative (X) and then Odd_Integer (Y);
         begin
            if Big_Result then
               return (if Neg then Negative_Infinity else Infinity);
            else
               return (if Neg then Negative_Zero else Zero);
            end if;
         end;
      elsif B < 0.0 and then Long_Float'Truncation (E) /= E then
         return NaN;
      elsif B < 0.0 then
         declare
            R : constant Long_Float := (abs B) ** E;
         begin
            return (if Odd_Integer (Y) then To_Bits (-R) else To_Bits (R));
         end;
      else
         return To_Bits (B ** E);
      end if;
   end Power;

   ------------------------------------------------------------------------
   --  Remainder, exactly, on the bits (as fmod does)
   ------------------------------------------------------------------------

   --  A finite nonzero X as M * 2**(E - 1075) with M in 2**52 .. 2**53 - 1.
   procedure Unpack (X : Double_Bits; M : out Unsigned_64; E : out Integer)
   with Pre  => Is_Finite (X) and then not Is_Zero (X),
        Post => M in Implicit .. 2 * Implicit - 1 and then E in -51 .. 2046
   is
   begin
      if Field (X) > 0 then
         M := (X and Fraction_Bits) or Implicit;
         E := Field (X);
      else
         M := X and Fraction_Bits;
         E := 1;
         while M < Implicit loop
            pragma Loop_Invariant (M in 1 .. Implicit - 1 and then E in -51 .. 1);
            pragma Loop_Variant (Increases => M);
            M := M * 2;
            E := E - 1;
         end loop;
      end if;
   end Unpack;

   --  M * 2**(E - 1075), exactly, when it is a double: M < 2**53.
   function Pack (Negative : Boolean; M : Unsigned_64; E : Integer) return Double_Bits
   with Pre => M in 1 .. 2 * Implicit - 1 and then E in -2100 .. 2046
   is
      MM : Unsigned_64 := M;
      EE : Integer := E;
      R  : Double_Bits;
   begin
      while MM < Implicit loop
         pragma Loop_Invariant (MM in 1 .. Implicit - 1 and then EE in -2153 .. 2046);
         pragma Loop_Variant (Increases => MM);
         MM := MM * 2;
         EE := EE - 1;
      end loop;
      if EE >= 1 then
         R := Shift_Left (Unsigned_64 (EE), 52) or (MM - Implicit);
      elsif 1 - EE < 64 then
         R := Shift_Right (MM, 1 - EE);
      else
         R := 0;
      end if;
      return (if Negative then R or Sign_Bit else R);
   end Pack;

   function Remainder (X, Y : Double_Bits) return Double_Bits is
      MX, MY : Unsigned_64;
      EX, EY : Integer;
   begin
      if Is_NaN (X) or else Is_NaN (Y) or else Is_Infinite (X) or else Is_Zero (Y) then
         return NaN;
      elsif Is_Infinite (Y) or else Is_Zero (X) or else Absolute (X) < Absolute (Y) then
         return X;
      end if;
      Unpack (X, MX, EX);
      Unpack (Y, MY, EY);
      while EX > EY loop
         pragma Loop_Invariant (MX < 2 * MY and then MY in Implicit .. 2 * Implicit - 1
                                and then EX in EY + 1 .. 2046 and then EY >= -51);
         pragma Loop_Variant (Decreases => EX);
         if MX >= MY then
            MX := MX - MY;
         end if;
         if MX = 0 then
            return X and Sign_Bit;
         end if;
         MX := MX * 2;
         EX := EX - 1;
      end loop;
      if MX >= MY then
         MX := MX - MY;
      end if;
      if MX = 0 then
         return X and Sign_Bit;
      end if;
      return Pack (Is_Negative (X), MX, EY);
   end Remainder;

   ------------------------------------------------------------------------
   --  Integers
   ------------------------------------------------------------------------

   function Bit_Length (V : Unsigned_64) return Natural
   with Post => Bit_Length'Result <= 64
   is
      N : Natural := 0;
      W : Unsigned_64 := V;
   begin
      while W /= 0 loop
         pragma Loop_Invariant (N < 64 and then W <= Shift_Right (Unsigned_64'Last, N));
         pragma Loop_Variant (Decreases => W);
         W := Shift_Right (W, 1);
         N := N + 1;
      end loop;
      return N;
   end Bit_Length;

   function From_Integer (I : Long_Long_Integer) return Double_Bits is
      Negative : constant Boolean := I < 0;
      Mag      : constant Unsigned_64 :=
        (if I = Long_Long_Integer'First then Sign_Bit
         elsif I < 0 then Unsigned_64 (-I) else Unsigned_64 (I));
      L        : constant Natural := Bit_Length (Mag);
      M        : Unsigned_64;
      E        : Integer;
   begin
      if Mag = 0 then
         return Zero;
      elsif L <= 53 then
         return Pack (Negative, Mag, 1075);
      end if;
      declare
         S    : constant Natural := L - 53;               --  1 .. 11
         Rest : constant Unsigned_64 := Mag and (Shift_Left (1, S) - 1);
         Half : constant Unsigned_64 := Shift_Left (1, S - 1);
      begin
         M := Shift_Right (Mag, S);
         E := 1075 + S;
         if Rest > Half or else (Rest = Half and then (M and 1) = 1) then
            M := M + 1;
            if M = 2 * Implicit then
               M := Implicit;
               E := E + 1;
            end if;
         end if;
         return Pack (Negative, M, E);
      end;
   end From_Integer;

   procedure To_Integer (X : Double_Bits; I : out Long_Long_Integer; Valid : out Boolean) is
      M : Unsigned_64;
      E : Integer;
      V : Unsigned_64;
   begin
      I := 0;
      Valid := Is_Finite (X);
      if not Valid or else Is_Zero (X) then
         return;
      end if;
      Unpack (X, M, E);
      E := E - 1075;
      if E > 10 then
         Valid := False;
         return;
      elsif E >= 0 then
         V := Shift_Left (M, E);
      elsif E > -64 then
         V := Shift_Right (M, -E);
      else
         V := 0;
      end if;
      I := (if Is_Negative (X) then -Long_Long_Integer (V) else Long_Long_Integer (V));
   end To_Integer;

   function To_Uint32 (X : Double_Bits) return Unsigned_32 is
      M : Unsigned_64;
      E : Integer;
      V : Unsigned_64;
   begin
      if not Is_Finite (X) or else Is_Zero (X) then
         return 0;
      end if;
      Unpack (X, M, E);
      E := E - 1075;
      if E >= 32 then
         return 0;
      elsif E >= 0 then
         V := Shift_Left (M, E) and 16#FFFF_FFFF#;
      elsif E > -64 then
         V := Shift_Right (M, -E) and 16#FFFF_FFFF#;
      else
         V := 0;
      end if;
      if Is_Negative (X) and then V /= 0 then
         V := 2**32 - V;
      end if;
      return Unsigned_32 (V);
   end To_Uint32;

   ------------------------------------------------------------------------
   --  Number::toString
   ------------------------------------------------------------------------

   --  A natural as decimal digits, least significant first.
   Max_Digits : constant := 850;   --  2**53 * 5**1126 (a subnormal, normalised) has 803; 2**1024 has 309
   type Digit is range 0 .. 9;
   type Digit_Array is array (1 .. Max_Digits) of Digit;
   type Decimal is record
      D   : Digit_Array := [others => 0];
      Len : Natural range 0 .. Max_Digits := 0;
   end record;

   procedure Times (N : in out Decimal; F : Natural)
   with Pre => F in 2 .. 10_000 and then N.Len <= Max_Digits - 5
   is
      Carry : Natural := 0;
   begin
      for K in 1 .. N.Len loop
         pragma Loop_Invariant (Carry < F);
         declare
            P : constant Natural := Natural (N.D (K)) * F + Carry;
         begin
            N.D (K) := Digit (P mod 10);
            Carry := P / 10;
         end;
      end loop;
      while Carry > 0 loop
         pragma Loop_Variant (Decreases => Carry);
         N.Len := N.Len + 1;
         N.D (N.Len) := Digit (Carry mod 10);
         Carry := Carry / 10;
      end loop;
   end Times;

   --  X, when it is a decimal of at most 15 digits with at most 22 after
   --  the point: the least P with X = M / 10**P rounded, M < 10**15, found by
   --  the machine's arithmetic. Two decimals of at most 15 digits never
   --  round to one double, so M is the only one there is, and its digits
   --  without their trailing zeros are the shortest. M is 0 for any other X.
   --  Long: X is in the range searched and no such decimal is it (the two
   --  roundings on the way are off by less than 1/4 at 10**15, so the
   --  nearest integer is M whenever there is one): it needs 16 or 17 digits.
   procedure Short_Decimal (X : Double_Bits; M : out Unsigned_64; P : out Natural; Long : out Boolean);

   procedure Short_Decimal (X : Double_Bits; M : out Unsigned_64; P : out Natural; Long : out Boolean)
   with SPARK_Mode => Off
   is
      F     : constant Long_Float := To_Float (X);
      Scale : Long_Float := 1.0;
   begin
      M := 0;
      P := 0;
      Long := False;
      if F < 1.0E-7 or else F >= 1.0E15 then
         return;
      end if;
      for Try in 0 .. 22 loop
         declare
            Y : constant Long_Float := F * Scale;
            N : Unsigned_64;
         begin
            exit when Y >= 1.0E15;
            N := Unsigned_64 (Y);            --  the nearest integer
            if N > 0 and then N < 10**15 and then Long_Float (N) / Scale = F then
               M := N;
               P := Try;
               return;
            end if;
         end;
         Scale := Scale * 10.0;              --  exact up to 10**22
      end loop;
      Long := True;
   end Short_Decimal;

   --  The shortest digits S (1 .. K), each a Character, with the decimal
   --  point N places from the left, that read back as the positive finite X.
   subtype Digit_Text is String (1 .. 17);

   procedure Shortest (X : Double_Bits; S : out Digit_Text; K : out Positive; N : out Integer)
   with Pre  => Is_Finite (X) and then not Is_Zero (X) and then not Is_Negative (X),
        Post => K <= 17 and then N in -400 .. 400
   is
      M     : Unsigned_64;
      E     : Integer;
      Exact : Decimal;
      Scale : Integer;   --  X = Exact * 10**Scale
      Long  : Boolean;
   begin
      S := [others => '0'];
      K := 17;
      N := 0;
      Unpack (X, M, E);
      E := E - 1075;
      --  A whole number up to 2**53: every integer there is a double, so no
      --  other digits read back as it, and its own are the shortest.
      if E in -52 .. 1 and then (M and (Shift_Left (1, Natural'Max (0, -E)) - 1)) = 0 then
         declare
            V    : Unsigned_64 := (if E >= 0 then Shift_Left (M, E) else Shift_Right (M, -E));
            Rev  : Digit_Text := [others => '0'];
            L    : Natural := 0;
         begin
            while V > 0 and then L < 17 loop
               pragma Loop_Variant (Decreases => V);
               L := L + 1;
               Rev (L) := Character'Val (Character'Pos ('0') + Natural (V mod 10));
               V := V / 10;
            end loop;
            for J in 1 .. L loop
               S (J) := Rev (L - J + 1);
            end loop;
            N := L;
            K := Natural'Max (1, L);
            while K > 1 and then S (K) = '0' loop
               K := K - 1;
            end loop;
            return;
         end;
      end if;
      declare
         V   : Unsigned_64;
         P   : Natural;
         Rev : Digit_Text := [others => '0'];
         L   : Natural := 0;
      begin
         Short_Decimal (X, V, P, Long);
         if V > 0 then
            while V > 0 and then L < 17 loop
               pragma Loop_Variant (Decreases => V);
               L := L + 1;
               Rev (L) := Character'Val (Character'Pos ('0') + Natural (V mod 10));
               V := V / 10;
            end loop;
            for J in 1 .. L loop
               S (J) := Rev (L - J + 1);
            end loop;
            N := L - P;
            K := Natural'Max (1, L);
            while K > 1 and then S (K) = '0' loop
               K := K - 1;
            end loop;
            return;
         end if;
      end;
      declare
         V : Unsigned_64 := M;
      begin
         while V > 0 loop
            pragma Loop_Invariant (Exact.Len < 20);
            pragma Loop_Variant (Decreases => V);
            Exact.Len := Exact.Len + 1;
            Exact.D (Exact.Len) := Digit (V mod 10);
            V := V / 10;
         end loop;
      end;
      if E >= 0 then
         for J in 1 .. E / 13 loop
            pragma Loop_Invariant (Exact.Len <= 20 + (J - 1) * 4);
            Times (Exact, 2**13);
         end loop;
         if E mod 13 > 0 then
            Times (Exact, 2**(E mod 13));
         end if;
         Scale := 0;
      else
         for J in 1 .. (-E) / 5 loop
            pragma Loop_Invariant (Exact.Len <= 20 + (J - 1) * 35 / 10 + 1);
            Times (Exact, 5**5);
         end loop;
         if (-E) mod 5 > 0 then
            Times (Exact, 5**((-E) mod 5));
         end if;
         Scale := E;
      end if;
      --  Round Exact to each length in turn; the first that reads back wins
      --  (17 digits always do).
      for Len in (if Long then 16 else 1) .. 17 loop
         declare
            Top   : Digit_Text := [others => '0'];
            Carry : Boolean;
            Point : Integer := Exact.Len + Scale;   --  digits before the point
            Drop  : constant Integer := Exact.Len - Len;
            Up    : Boolean := False;
         begin
            for J in 1 .. Len loop
               Top (J) := (if Exact.Len - J + 1 >= 1
                           then Character'Val (Character'Pos ('0') + Natural (Exact.D (Exact.Len - J + 1)))
                           else '0');
            end loop;
            if Drop > 0 then
               declare
                  Next  : constant Digit := Exact.D (Drop);
                  Below : Boolean := False;
               begin
                  for J in 1 .. Drop - 1 loop
                     if Exact.D (J) /= 0 then
                        Below := True;
                     end if;
                  end loop;
                  Up := Next > 5 or else (Next = 5 and then (Below or else Character'Pos (Top (Len)) mod 2 = 1));
               end;
            end if;
            if Up then
               Carry := True;
               for J in reverse 1 .. Len loop
                  if Carry then
                     if Top (J) = '9' then
                        Top (J) := '0';
                     else
                        Top (J) := Character'Succ (Top (J));
                        Carry := False;
                     end if;
                  end if;
               end loop;
               if Carry then                         --  999 became 1000
                  Top := [others => '0'];
                  Top (1) := '1';
                  Point := Point + 1;
               end if;
            end if;
            --  Read "<digits>e<exponent>" back with the literal reader.
            declare
               Exp    : constant Integer := Point - Len;
               Img    : constant String := Integer'Image (abs Exp);
               Lit    : Interpres.Lexer.Text (1 .. Len + 2 + Img'Length) := [others => Character'Pos ('0')];
               P      : Natural := 0;
               Value  : Double_Bits;
               Legacy : Boolean;
               Status : Number_Status;
            begin
               for J in 1 .. Len loop
                  P := P + 1;
                  Lit (P) := Character'Pos (Top (J));
               end loop;
               P := P + 1;
               Lit (P) := Character'Pos ('e');
               P := P + 1;
               Lit (P) := Character'Pos (if Exp < 0 then '-' else '+');
               for J in Img'First + 1 .. Img'Last loop
                  P := P + 1;
                  Lit (P) := Character'Pos (Img (J));
               end loop;
               if Len = 17 then
                  Value := X;
                  Status := Ok;
               else
                  Numeric_Value (Lit, 1, P, Value, Legacy, Status);
               end if;
               if Status = Ok and then Value = X then
                  --  Trailing zeros are not digits of s (k is the least).
                  K := Len;
                  while K > 1 and then Top (K) = '0' loop
                     K := K - 1;
                  end loop;
                  S := Top;
                  N := Point;
                  return;
               end if;
            end;
         end;
      end loop;
   end Shortest;

   procedure Image (X : Double_Bits; S : out String; Last : out Natural) is
      procedure Put (C : Character) is
      begin
         Last := Last + 1;
         S (Last) := C;
      end Put;
      procedure Put (T : String) is
      begin
         for C of T loop
            Put (C);
         end loop;
      end Put;
      Digits_Of : Digit_Text;
      K         : Positive;
      N         : Integer;
   begin
      S := [others => ' '];
      Last := 0;
      if Is_NaN (X) then
         Put ("NaN");
         return;
      elsif Is_Zero (X) then
         Put ('0');
         return;
      elsif Is_Negative (X) then
         Put ('-');
      end if;
      if Is_Infinite (X) then
         Put ("Infinity");
         return;
      end if;
      Shortest (Absolute (X), Digits_Of, K, N);
      if K = N then
         S (Last + 1 .. Last + K) := Digits_Of (1 .. K);
         Last := Last + K;
      elsif K < N and then N <= 21 then
         Put (Digits_Of (1 .. K));
         for J in K + 1 .. N loop
            Put ('0');
         end loop;
      elsif 0 < N and then N <= 21 then
         Put (Digits_Of (1 .. N));
         Put ('.');
         Put (Digits_Of (N + 1 .. K));
      elsif -6 < N and then N <= 0 then
         Put ("0.");
         for J in 1 .. -N loop
            Put ('0');
         end loop;
         Put (Digits_Of (1 .. K));
      else
         Put (Digits_Of (1));
         if K > 1 then
            Put ('.');
            Put (Digits_Of (2 .. K));
         end if;
         Put ('e');
         Put (if N - 1 < 0 then '-' else '+');
         declare
            Img : constant String := Integer'Image (abs (N - 1));
         begin
            Put (Img (Img'First + 1 .. Img'Last));
         end;
      end if;
   end Image;

end Interpres.Doubles;
