with Ada.Unchecked_Conversion;
with Interfaces; use Interfaces;

package body Interpres.Numbers with SPARK_Mode is

   ------------------------------------------------------------------------
   --  Big naturals: little-endian 32-bit limbs, Len of them in use.
   ------------------------------------------------------------------------

   Max_Limbs : constant := 160;   --  5,120 bits: every number below needs fewer
   type Limb_Array is array (1 .. Max_Limbs) of Unsigned_32;
   type Big is record
      L   : Limb_Array := [others => 0];
      Len : Natural range 0 .. Max_Limbs := 0;   --  L (Len) /= 0 when Len > 0
   end record;

   --  Overflow past Max_Limbs: the caller's bounds rule it out, and a
   --  number grown that far is reported, not wrapped.
   procedure Mul_Add (B : in out Big; M : Unsigned_32; A : Unsigned_32; Overflow : in out Boolean) is
      Carry : Unsigned_64 := Unsigned_64 (A);
   begin
      for K in 1 .. B.Len loop
         declare
            P : constant Unsigned_64 := Unsigned_64 (B.L (K)) * Unsigned_64 (M) + Carry;
         begin
            B.L (K) := Unsigned_32 (P and 16#FFFF_FFFF#);
            Carry := Shift_Right (P, 32);
         end;
      end loop;
      if Carry /= 0 then
         if B.Len = Max_Limbs then
            Overflow := True;
         else
            B.Len := B.Len + 1;
            B.L (B.Len) := Unsigned_32 (Carry);
         end if;
      end if;
      while B.Len > 0 and then B.L (B.Len) = 0 loop
         pragma Loop_Invariant (B.Len > 0);
         B.Len := B.Len - 1;
      end loop;
   end Mul_Add;

   function Bit_Length (B : Big) return Natural is
      N : Natural := 0;
      V : Unsigned_32;
   begin
      if B.Len = 0 then
         return 0;
      end if;
      V := B.L (B.Len);
      while V /= 0 loop
         pragma Loop_Invariant (N < 32);
         pragma Loop_Variant (Decreases => V);
         V := Shift_Right (V, 1);
         N := N + 1;
      end loop;
      return (B.Len - 1) * 32 + N;
   end Bit_Length;

   function Bit (B : Big; K : Natural) return Boolean is
     (K / 32 + 1 <= B.Len and then (Shift_Right (B.L (K / 32 + 1), K mod 32) and 1) = 1);

   --  B times 2**K.
   procedure Shift_Up (B : in out Big; K : Natural; Overflow : in out Boolean) is
      Words : constant Natural := K / 32;
      Bits  : constant Natural := K mod 32;
      R     : Big;
   begin
      if B.Len = 0 then
         return;
      elsif B.Len + Words + 1 > Max_Limbs then
         Overflow := True;
         return;
      end if;
      for J in 1 .. B.Len loop
         declare
            V : constant Unsigned_64 := Shift_Left (Unsigned_64 (B.L (J)), Bits);
         begin
            R.L (J + Words) := R.L (J + Words) or Unsigned_32 (V and 16#FFFF_FFFF#);
            R.L (J + Words + 1) := Unsigned_32 (Shift_Right (V, 32));
         end;
      end loop;
      R.Len := B.Len + Words + 1;
      while R.Len > 0 and then R.L (R.Len) = 0 loop
         pragma Loop_Invariant (R.Len > 0);
         R.Len := R.Len - 1;
      end loop;
      B := R;
   end Shift_Up;

   function "<=" (A, B : Big) return Boolean is
   begin
      if A.Len /= B.Len then
         return A.Len < B.Len;
      end if;
      for K in reverse 1 .. A.Len loop
         if A.L (K) /= B.L (K) then
            return A.L (K) < B.L (K);
         end if;
      end loop;
      return True;
   end "<=";

   --  A minus B, where B <= A.
   procedure Subtract (A : in out Big; B : Big) is
      Borrow : Unsigned_64 := 0;
   begin
      for K in 1 .. A.Len loop
         declare
            Sub : constant Unsigned_64 := (if K <= B.Len then Unsigned_64 (B.L (K)) else 0) + Borrow;
            V   : constant Unsigned_64 := Unsigned_64 (A.L (K));
         begin
            if V >= Sub then
               A.L (K) := Unsigned_32 (V - Sub);
               Borrow := 0;
            else
               A.L (K) := Unsigned_32 (V + 2**32 - Sub);
               Borrow := 1;
            end if;
         end;
      end loop;
      while A.Len > 0 and then A.L (A.Len) = 0 loop
         pragma Loop_Invariant (A.Len > 0);
         A.Len := A.Len - 1;
      end loop;
   end Subtract;

   ------------------------------------------------------------------------
   --  Rounding: M * 2**E, with Sticky saying whether anything nonzero lay
   --  below M's last bit, to the nearest double, ties to even.
   ------------------------------------------------------------------------

   function Bits_Of (V : Unsigned_64) return Natural is
      N : Natural := 0;
      W : Unsigned_64 := V;
   begin
      while W /= 0 loop
         pragma Loop_Invariant (N < 64);
         pragma Loop_Variant (Decreases => W);
         W := Shift_Right (W, 1);
         N := N + 1;
      end loop;
      return N;
   end Bits_Of;

   --  The bits of Kept * 2**Exp, which a double holds exactly (Kept < 2**54,
   --  and Exp >= -1074 when Kept is not zero), or Infinity past the largest.
   function Encode (Kept : Unsigned_64; Exp : Integer) return Double_Bits
   with Pre => Kept < 2**54 and then Exp in -1_100 .. 20_000
   is
      B   : constant Natural := Bits_Of (Kept);
      Top : constant Integer := Exp + B - 1;
   begin
      if Kept = 0 then
         return 0;
      elsif Top > 1023 then
         return Positive_Infinity;
      elsif Top < -1022 then
         --  Subnormal: the fraction field is Kept * 2**(Exp + 1074).
         return (if Exp + 1074 in 0 .. 52 then Shift_Left (Kept, Exp + 1074) else 0);
      else
         declare
            M : constant Unsigned_64 := (if B <= 53 then Shift_Left (Kept, 53 - B) else Shift_Right (Kept, B - 53));
         begin
            return Shift_Left (Unsigned_64 (Top + 1023), 52) or (M and (2**52 - 1));
         end;
      end if;
   end Encode;

   --  M * 2**E, with Sticky saying whether anything nonzero lay below M's
   --  last bit, to the nearest double, ties to even. When Sticky, M has at
   --  least 55 bits, so the sticky part is below the rounding bit.
   function Round (M : Unsigned_64; E : Integer; Sticky : Boolean) return Double_Bits
   with Pre => E in -20_000 .. 20_000
   is
      Bits : constant Natural := Bits_Of (M);
   begin
      if M = 0 then
         return 0;
      end if;
      declare
         Top   : constant Integer := E + Bits - 1;             --  the exponent of M's top bit
         Prec  : constant Integer :=                           --  bits a double keeps there
           (if Top >= -1022 then 53 else 53 - (-1022 - Top));
         Drop  : constant Integer := Bits - Prec;              --  bits to round away
         Kept  : Unsigned_64;
      begin
         if Top > 1023 then
            return Positive_Infinity;
         elsif Prec < 0 then
            return 0;                       --  below half the smallest subnormal
         elsif Drop <= 0 then
            return Encode (M, E);
         end if;
         declare
            Half  : constant Unsigned_64 := Shift_Left (1, Drop - 1);
            Lower : constant Unsigned_64 := (if Drop >= 64 then M else M and (Shift_Left (1, Drop) - 1));
         begin
            Kept := (if Drop >= 64 then 0 else Shift_Right (M, Drop));
            if Lower > Half or else (Lower = Half and then (Sticky or else (Kept and 1) = 1)) then
               Kept := Kept + 1;
            end if;
            return Encode (Kept, E + Drop);
         end;
      end;
   end Round;

   --  The double nearest B (nonzero).
   function Round_Big (B : Big) return Double_Bits is
      N : constant Natural := Bit_Length (B);
      M : Unsigned_64 := 0;
      Sticky : Boolean := False;
      From : constant Integer := Integer'Max (0, N - 64);
   begin
      for K in reverse From .. N - 1 loop
         M := Shift_Left (M, 1) or (if Bit (B, K) then 1 else 0);
      end loop;
      for K in 0 .. From - 1 loop
         if Bit (B, K) then
            Sticky := True;
            exit;
         end if;
      end loop;
      return Round (M, From, Sticky);
   end Round_Big;

   ------------------------------------------------------------------------
   --  The literal
   ------------------------------------------------------------------------

   function Digit_Value (B : Byte) return Integer is
     (case B is
         when 16#30# .. 16#39# => Integer (B) - 16#30#,
         when 16#41# .. 16#46# => Integer (B) - 16#41# + 10,
         when 16#61# .. 16#66# => Integer (B) - 16#61# + 10,
         when others => -1);

   function Is_Char (B : Byte; C : Character) return Boolean is (B = Byte (Character'Pos (C)));

   ------------------------------------------------------------------------
   --  The common literal, by the machine's arithmetic
   ------------------------------------------------------------------------

   type Power_Table is array (0 .. 22) of Long_Float;
   --  Every one is exactly a double (5**22 < 2**53).
   Powers : constant Power_Table :=
     [1.0E0, 1.0E1, 1.0E2, 1.0E3, 1.0E4, 1.0E5, 1.0E6, 1.0E7, 1.0E8, 1.0E9, 1.0E10, 1.0E11, 1.0E12, 1.0E13,
      1.0E14, 1.0E15, 1.0E16, 1.0E17, 1.0E18, 1.0E19, 1.0E20, 1.0E21, 1.0E22];

   --  A plain decimal (digits, at most one point, an exponent) whose
   --  digits make an integer M <= 2**53 and whose scale is a power of ten
   --  up to 22: both are doubles, so one multiplication or division of
   --  them, which the machine rounds correctly, is the value (Clinger's
   --  fast path). Done False for any other text, which is then read the
   --  general way. The bodies of arithmetic are outside SPARK, as in
   --  Interpres.Doubles.
   procedure Simple_Decimal (S : Text; First, Last : Positive; Value : out Double_Bits; Done : out Boolean)
   with Pre => First <= Last and then First >= S'First and then Last <= S'Last;

   procedure Simple_Decimal (S : Text; First, Last : Positive; Value : out Double_Bits; Done : out Boolean)
   with SPARK_Mode => Off
   is
      function To_Bits is new Ada.Unchecked_Conversion (Long_Float, Double_Bits);
      M      : Unsigned_64 := 0;
      Scale  : Integer := 0;
      Digs   : Natural := 0;       --  digits read (any)
      Point  : Boolean := False;
      K      : Positive := First;
   begin
      Value := 0;
      Done := False;
      --  A 0 before another digit: a legacy octal, or a NonOctalDecimal.
      if Last > First and then S (First) = 16#30# and then S (First + 1) in 16#30# .. 16#39# then
         return;
      end if;
      while K <= Last loop
         if S (K) in 16#30# .. 16#39# then
            if M >= 900_719_925_474_099 then   --  M * 10 + 9 might pass 2**53
               return;
            end if;
            M := M * 10 + Unsigned_64 (S (K) - 16#30#);
            Digs := Digs + 1;
            if Point then
               Scale := Scale - 1;
            end if;
         elsif S (K) = 16#2E# and then not Point then
            Point := True;
         else
            exit;
         end if;
         K := K + 1;
      end loop;
      if Digs = 0 then
         return;
      end if;
      if K <= Last then
         if S (K) not in 16#45# | 16#65# or else K = Last then
            return;
         end if;
         declare
            Neg : Boolean := False;
            Exp : Natural := 0;
         begin
            K := K + 1;
            if S (K) in 16#2B# | 16#2D# then
               Neg := S (K) = 16#2D#;
               K := K + 1;
            end if;
            if K > Last or else Last - K > 3 then
               return;
            end if;
            while K <= Last loop
               if S (K) not in 16#30# .. 16#39# then
                  return;
               end if;
               Exp := Exp * 10 + Natural (S (K) - 16#30#);
               K := K + 1;
            end loop;
            Scale := Scale + (if Neg then -Exp else Exp);
         end;
      end if;
      if M = 0 then
         Done := True;
      elsif Scale in 0 .. 22 then
         Value := To_Bits (Long_Float (M) * Powers (Scale));
         Done := True;
      elsif Scale in -22 .. -1 then
         Value := To_Bits (Long_Float (M) / Powers (-Scale));
         Done := True;
      end if;
   end Simple_Decimal;

   --  The significant decimal digits kept: past them only whether any is
   --  nonzero matters, which a final 1 stands for (800 > 767, the most a
   --  halfway case between two doubles can need).
   Max_Digits : constant := 800;

   procedure General_Value
     (S      : Text;
      First  : Positive;
      Last   : Positive;
      Value  : out Double_Bits;
      Legacy : out Boolean;
      Result : out Number_Status)
   with Pre => First <= Last and then First >= S'First and then Last <= S'Last and then S'Last < Positive'Last - 4
   is
      Overflow : Boolean := False;
      D        : Big;
   begin
      Value := 0;
      Legacy := False;
      Result := Ok;
      if Is_Char (S (Last), 'n') then
         Result := Big_Int;
         return;
      end if;

      if Last > First and then Is_Char (S (First), '0')
        and then (for some C of String'("xXoObB") => Is_Char (S (First + 1), C))
      then
         --  Hexadecimal, octal or binary: exact in D, rounded once.
         declare
            Radix : constant Unsigned_32 :=
              (if Is_Char (S (First + 1), 'x') or else Is_Char (S (First + 1), 'X') then 16
               elsif Is_Char (S (First + 1), 'o') or else Is_Char (S (First + 1), 'O') then 8 else 2);
         begin
            for K in First + 2 .. Last loop
               if not Is_Char (S (K), '_') then
                  if Digit_Value (S (K)) not in 0 .. Integer (Radix) - 1 then
                     Result := Bad_Literal;
                     return;
                  end if;
                  if D.Len = 0 and then Digit_Value (S (K)) = 0 then
                     null;   --  a leading zero
                  elsif Bit_Length (D) > 1100 then
                     --  Past 2**1100 a double is Infinity whatever follows.
                     Value := Positive_Infinity;
                     return;
                  else
                     Mul_Add (D, Radix, Unsigned_32 (Digit_Value (S (K))), Overflow);
                  end if;
               end if;
            end loop;
            Value := (if D.Len = 0 then 0 else Round_Big (D));
            return;
         end;
      end if;

      --  Legacy octal: 0 then octal digits only.
      if Last > First and then Is_Char (S (First), '0') and then Digit_Value (S (First + 1)) in 0 .. 9 then
         Legacy := True;
         if (for all K in First + 1 .. Last => Digit_Value (S (K)) in 0 .. 7) then
            for K in First + 1 .. Last loop
               if D.Len > 0 or else Digit_Value (S (K)) > 0 then
                  if Bit_Length (D) > 1100 then
                     Value := Positive_Infinity;
                     return;
                  end if;
                  Mul_Add (D, 8, Unsigned_32 (Digit_Value (S (K))), Overflow);
               end if;
            end loop;
            Value := (if D.Len = 0 then 0 else Round_Big (D));
            return;
         end if;
         --  Else NonOctalDecimalIntegerLiteral (08, 09.5): read as decimal.
      end if;

      --  Decimal: the digits (point removed) in D, then the exponent.
      declare
         Kept     : Natural := 0;           --  significant digits in D
         Dropped  : Boolean := False;       --  a nonzero digit past Max_Digits
         Scale    : Integer := 0;           --  value = D * 10**Scale
         In_Frac  : Boolean := False;
         K        : Positive := First;
         Exp      : Integer := 0;
      begin
         while K <= Last loop
            exit when Is_Char (S (K), 'e') or else Is_Char (S (K), 'E');
            if Is_Char (S (K), '.') then
               In_Frac := True;
            elsif not Is_Char (S (K), '_') then
               declare
                  V : constant Integer := Digit_Value (S (K));
               begin
                  if V not in 0 .. 9 then
                     Result := Bad_Literal;
                     return;
                  end if;
                  if Kept = 0 and then V = 0 then
                     if In_Frac then
                        Scale := Scale - 1;   --  leading zeros of a fraction
                     end if;
                  elsif Kept < Max_Digits then
                     Mul_Add (D, 10, Unsigned_32 (V), Overflow);
                     Kept := Kept + 1;
                     if In_Frac then
                        Scale := Scale - 1;
                     end if;
                  else
                     if V /= 0 then
                        Dropped := True;
                     end if;
                     if not In_Frac then
                        Scale := Scale + 1;   --  an integer digit not kept still counts
                     end if;
                  end if;
               end;
            end if;
            exit when K = Last;
            K := K + 1;
         end loop;
         if K <= Last and then (Is_Char (S (K), 'e') or else Is_Char (S (K), 'E')) then
            declare
               Neg : Boolean := False;
               J   : Positive := K + 1;
            begin
               if J <= Last and then (Is_Char (S (J), '+') or else Is_Char (S (J), '-')) then
                  Neg := Is_Char (S (J), '-');
                  J := J + 1;
               end if;
               while J <= Last loop
                  if not Is_Char (S (J), '_') then
                     if Digit_Value (S (J)) not in 0 .. 9 then
                        Result := Bad_Literal;
                        return;
                     end if;
                     if Exp < 100_000 then
                        Exp := Exp * 10 + Digit_Value (S (J));   --  saturates: past it the value is 0 or Infinity
                     end if;
                  end if;
                  exit when J = Last;
                  J := J + 1;
               end loop;
               if Neg then
                  Exp := -Exp;
               end if;
            end;
         end if;
         if D.Len = 0 then
            Value := 0;
            return;
         end if;
         if Dropped then
            --  The digits past the kept ones, as a final 1.
            Mul_Add (D, 10, 1, Overflow);
            Scale := Scale - 1;
         end if;
         Scale := Scale + Exp;
         --  Kept digits <= 801: D < 10**801. So D * 10**Scale >= 10**(Scale) and
         --  < 10**(Scale + 801).
         if Scale > 310 then
            Value := Positive_Infinity;
         elsif Scale + Kept + 1 < -330 then
            Value := 0;
         elsif Scale >= 0 then
            for J in 1 .. Scale loop
               Mul_Add (D, 10, 0, Overflow);
            end loop;
            Value := Round_Big (D);
         else
            --  D / 10**(-Scale): a quotient of 55 or more bits, then the rest.
            declare
               Den  : Big;
               Num  : Big := D;
               Q    : Unsigned_64 := 0;
               Sh   : Integer;
               Rest : Boolean;
            begin
               Den.L (1) := 1;
               Den.Len := 1;
               for J in 1 .. -Scale loop
                  Mul_Add (Den, 10, 0, Overflow);
               end loop;
               --  Num * 2**Sh / Den in [2**55, 2**57): Num shifted up, or Den
               --  when Num is the larger.
               Sh := 56 + Bit_Length (Den) - Bit_Length (Num);
               if Sh > 0 then
                  Shift_Up (Num, Sh, Overflow);
               elsif Sh < 0 then
                  Shift_Up (Den, -Sh, Overflow);
               end if;
               --  Long division a bit at a time: Den is set against Num's top
               --  once, then Num moves up a bit for each bit of the quotient.
               declare
                  Top : constant Integer := Integer'Min (Bit_Length (Num) - Bit_Length (Den) + 1, 62);
               begin
                  if Top >= 0 then
                     Shift_Up (Den, Top, Overflow);
                     for Bit_K in reverse 0 .. Top loop
                        if Den <= Num then
                           Subtract (Num, Den);
                           Q := Q or Shift_Left (1, Bit_K);
                        end if;
                        exit when Num.Len = 0;
                        if Bit_K > 0 then
                           Mul_Add (Num, 2, 0, Overflow);
                        end if;
                     end loop;
                  end if;
               end;
               Rest := Num.Len > 0;
               Value := Round (Q, -Sh, Rest);
            end;
         end if;
      end;
      if Overflow then
         Result := Bad_Literal;   --  cannot be: Max_Limbs holds every number above
      end if;
   end General_Value;

   procedure Numeric_Value
     (S      : Text;
      First  : Positive;
      Last   : Positive;
      Value  : out Double_Bits;
      Legacy : out Boolean;
      Result : out Number_Status)
   is
      Done : Boolean;
   begin
      Simple_Decimal (S, First, Last, Value, Done);
      if Done then
         Legacy := False;
         Result := Ok;
      else
         General_Value (S, First, Last, Value, Legacy, Result);
      end if;
   end Numeric_Value;

end Interpres.Numbers;
