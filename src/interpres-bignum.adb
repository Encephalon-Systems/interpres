package body Interpres.Bignum is

   ------------------------------------------------------------ magnitudes

   --  Drop leading zero limbs.
   function Norm (M : Mag) return Mag is
      L : Natural := M'Last;
   begin
      while L >= M'First and then M (L) = 0 loop
         L := L - 1;
      end loop;
      return M (M'First .. L);
   end Norm;

   function Of_Mag (M : Mag; Neg : Boolean) return Big is
      N : constant Mag := Norm (M);
   begin
      return (Len => N'Length, Neg => Neg and then N'Length > 0, M => N);
   end Of_Mag;

   function Cmp_Mag (A, B : Mag) return Integer is
   begin
      if A'Length /= B'Length then
         return (if A'Length < B'Length then -1 else 1);
      end if;
      for K in reverse 0 .. A'Length - 1 loop
         if A (A'First + K) /= B (B'First + K) then
            return (if A (A'First + K) < B (B'First + K) then -1 else 1);
         end if;
      end loop;
      return 0;
   end Cmp_Mag;

   function Add_Mag (A, B : Mag) return Mag is
      N     : constant Natural := Natural'Max (A'Length, B'Length) + 1;
      R     : Mag (1 .. N);
      Carry : Unsigned_64 := 0;
   begin
      for K in 1 .. N loop
         declare
            X : constant Unsigned_64 := (if K <= A'Length then Unsigned_64 (A (A'First + K - 1)) else 0);
            Y : constant Unsigned_64 := (if K <= B'Length then Unsigned_64 (B (B'First + K - 1)) else 0);
            S : constant Unsigned_64 := X + Y + Carry;
         begin
            R (K) := Unsigned_32 (S and 16#FFFF_FFFF#);
            Carry := Shift_Right (S, 32);
         end;
      end loop;
      return Norm (R);
   end Add_Mag;

   --  A - B, A >= B.
   function Sub_Mag (A, B : Mag) return Mag is
      R      : Mag (1 .. A'Length);
      Borrow : Unsigned_64 := 0;
   begin
      for K in 1 .. A'Length loop
         declare
            X : constant Unsigned_64 := Unsigned_64 (A (A'First + K - 1));
            Y : constant Unsigned_64 := (if K <= B'Length then Unsigned_64 (B (B'First + K - 1)) else 0) + Borrow;
         begin
            if X >= Y then
               R (K) := Unsigned_32 (X - Y);
               Borrow := 0;
            else
               R (K) := Unsigned_32 (X + 2**32 - Y);
               Borrow := 1;
            end if;
         end;
      end loop;
      return Norm (R);
   end Sub_Mag;

   function Mul_Mag (A, B : Mag) return Mag is
      R : Mag (1 .. A'Length + B'Length) := [others => 0];
   begin
      for I in 0 .. A'Length - 1 loop
         declare
            Carry : Unsigned_64 := 0;
            X     : constant Unsigned_64 := Unsigned_64 (A (A'First + I));
         begin
            if X /= 0 then
               for J in 0 .. B'Length - 1 loop
                  declare
                     T : constant Unsigned_64 :=
                       X * Unsigned_64 (B (B'First + J)) + Unsigned_64 (R (I + J + 1)) + Carry;
                  begin
                     R (I + J + 1) := Unsigned_32 (T and 16#FFFF_FFFF#);
                     Carry := Shift_Right (T, 32);
                  end;
               end loop;
               declare
                  K : Natural := I + B'Length + 1;
               begin
                  while Carry /= 0 and then K <= R'Last loop
                     declare
                        T : constant Unsigned_64 := Unsigned_64 (R (K)) + Carry;
                     begin
                        R (K) := Unsigned_32 (T and 16#FFFF_FFFF#);
                        Carry := Shift_Right (T, 32);
                     end;
                     K := K + 1;
                  end loop;
               end;
            end if;
         end;
      end loop;
      return Norm (R);
   end Mul_Mag;

   function Bits_Of (M : Mag) return Natural is
   begin
      if M'Length = 0 then
         return 0;
      end if;
      declare
         Top : Unsigned_32 := M (M'Last);
         N   : Natural := 0;
      begin
         while Top /= 0 loop
            N := N + 1;
            Top := Shift_Right (Top, 1);
         end loop;
         return (M'Length - 1) * 32 + N;
      end;
   end Bits_Of;

   function Bit (M : Mag; K : Natural) return Boolean is
     (K / 32 < M'Length and then (Shift_Right (M (M'First + K / 32), K mod 32) and 1) = 1);

   function Shl_Mag (M : Mag; N : Natural) return Mag is
      Limbs : constant Natural := N / 32;
      Bits  : constant Natural := N mod 32;
      R     : Mag (1 .. M'Length + Limbs + 1) := [others => 0];
   begin
      for K in 0 .. M'Length - 1 loop
         declare
            X : constant Unsigned_64 := Shift_Left (Unsigned_64 (M (M'First + K)), Bits);
         begin
            R (K + Limbs + 1) := R (K + Limbs + 1) or Unsigned_32 (X and 16#FFFF_FFFF#);
            R (K + Limbs + 2) := R (K + Limbs + 2) or Unsigned_32 (Shift_Right (X, 32));
         end;
      end loop;
      return Norm (R);
   end Shl_Mag;

   function Shr_Mag (M : Mag; N : Natural) return Mag is
      Limbs : constant Natural := N / 32;
      Bits  : constant Natural := N mod 32;
   begin
      if Limbs >= M'Length then
         return [];
      end if;
      declare
         R : Mag (1 .. M'Length - Limbs) := [others => 0];
      begin
         for K in R'Range loop
            declare
               Lo : constant Unsigned_64 := Unsigned_64 (M (M'First + Limbs + K - 1));
               Hi : constant Unsigned_64 :=
                 (if Limbs + K < M'Length then Unsigned_64 (M (M'First + Limbs + K)) else 0);
               X  : constant Unsigned_64 := Shift_Right (Lo or Shift_Left (Hi, 32), Bits);
            begin
               R (K) := Unsigned_32 (X and 16#FFFF_FFFF#);
            end;
         end loop;
         return Norm (R);
      end;
   end Shr_Mag;

   --  Q and R of A / D for one limb D.
   procedure Div_Small (A : Mag; D : Unsigned_32; Q : out Mag; R : out Unsigned_32) is
      Rem_V : Unsigned_64 := 0;
   begin
      for K in reverse A'Range loop
         declare
            Cur : constant Unsigned_64 := Shift_Left (Rem_V, 32) or Unsigned_64 (A (K));
         begin
            Q (Q'First + K - A'First) := Unsigned_32 (Cur / Unsigned_64 (D));
            Rem_V := Cur mod Unsigned_64 (D);
         end;
      end loop;
      R := Unsigned_32 (Rem_V);
   end Div_Small;

   --  Q and R of A / B (B not zero): Knuth's algorithm D.
   --  Q is A'Length limbs, R is B'Length; both come back normalised to
   --  their first Q_Len and R_Len limbs.
   procedure Div_Mag (A, B : Mag; Q : out Mag; Q_Len : out Natural; R : out Mag; R_Len : out Natural) is
      procedure Set_Q (M : Mag) is
         N : constant Mag := Norm (M);
      begin
         Q := [others => 0];
         Q (Q'First .. Q'First + N'Length - 1) := N;
         Q_Len := N'Length;
      end Set_Q;

      procedure Set_R (M : Mag) is
         N : constant Mag := Norm (M);
      begin
         R := [others => 0];
         R (R'First .. R'First + N'Length - 1) := N;
         R_Len := N'Length;
      end Set_R;
   begin
      if Cmp_Mag (A, B) < 0 then
         Set_Q ([]);
         Set_R (A);
         return;
      end if;
      if B'Length = 1 then
         declare
            QM : Mag (1 .. A'Length);
            RM : Unsigned_32;
         begin
            Div_Small (A, B (B'First), QM, RM);
            Set_Q (QM);
            Set_R ([1 => RM]);
         end;
         return;
      end if;
      declare
         --  Normalise so the divisor's top limb has its high bit set.
         S   : constant Natural := 32 - (Bits_Of (B) - (B'Length - 1) * 32);
         V   : constant Mag := Shl_Mag (B, S);
         UN  : constant Mag := Shl_Mag (A, S);
         N   : constant Natural := V'Length;
         U   : Mag (1 .. UN'Length + 1) := [others => 0];
         M   : Natural;
         QM  : Mag (1 .. A'Length) := [others => 0];
         Bs  : constant Unsigned_64 := 2**32;
      begin
         U (1 .. UN'Length) := UN;
         M := U'Length - N - 1;
         for J in reverse 0 .. M loop
            declare
               Num  : constant Unsigned_64 := Shift_Left (Unsigned_64 (U (J + N + 1)), 32) or Unsigned_64 (U (J + N));
               Qhat : Unsigned_64 := Num / Unsigned_64 (V (N));
               Rhat : Unsigned_64 := Num mod Unsigned_64 (V (N));
               Borrow : Integer_64 := 0;
               Carry  : Unsigned_64 := 0;
            begin
               while Qhat >= Bs
                 or else Qhat * Unsigned_64 (V (N - 1)) > Shift_Left (Rhat, 32) + Unsigned_64 (U (J + N - 1))
               loop
                  Qhat := Qhat - 1;
                  Rhat := Rhat + Unsigned_64 (V (N));
                  exit when Rhat >= Bs;
               end loop;
               --  U (J .. J + N) -= Qhat * V
               for I in 1 .. N loop
                  declare
                     P : constant Unsigned_64 := Qhat * Unsigned_64 (V (I)) + Carry;
                     T : Integer_64;
                  begin
                     Carry := Shift_Right (P, 32);
                     T := Integer_64 (U (J + I)) - Integer_64 (P and 16#FFFF_FFFF#) + Borrow;
                     if T < 0 then
                        U (J + I) := Unsigned_32 (T + 2**32);
                        Borrow := -1;
                     else
                        U (J + I) := Unsigned_32 (T);
                        Borrow := 0;
                     end if;
                  end;
               end loop;
               declare
                  T : constant Integer_64 := Integer_64 (U (J + N + 1)) - Integer_64 (Carry) + Borrow;
               begin
                  if T < 0 then
                     U (J + N + 1) := Unsigned_32 (T + 2**32);
                     --  Too far: add V back once.
                     Qhat := Qhat - 1;
                     declare
                        C : Unsigned_64 := 0;
                     begin
                        for I in 1 .. N loop
                           declare
                              X : constant Unsigned_64 := Unsigned_64 (U (J + I)) + Unsigned_64 (V (I)) + C;
                           begin
                              U (J + I) := Unsigned_32 (X and 16#FFFF_FFFF#);
                              C := Shift_Right (X, 32);
                           end;
                        end loop;
                        U (J + N + 1) := Unsigned_32 ((Unsigned_64 (U (J + N + 1)) + C) and 16#FFFF_FFFF#);
                     end;
                  else
                     U (J + N + 1) := Unsigned_32 (T);
                  end if;
               end;
               if J + 1 <= QM'Last then
                  QM (J + 1) := Unsigned_32 (Qhat);
               end if;
            end;
         end loop;
         Set_Q (QM);
         Set_R (Shr_Mag (Norm (U (1 .. N)), S));
      end;
   end Div_Mag;

   ------------------------------------------------------------- signed

   function Make (I : Long_Long_Integer) return Big is
      U : Unsigned_64;
   begin
      if I = 0 then
         return Zero;
      end if;
      U := (if I < 0 then Unsigned_64 (-(I + 1)) + 1 else Unsigned_64 (I));
      return Of_Mag ([Unsigned_32 (U and 16#FFFF_FFFF#), Unsigned_32 (Shift_Right (U, 32))], I < 0);
   end Make;

   function From_Double (D : Long_Float) return Big is
      X : Long_Float := abs D;
      N : Natural := 0;
   begin
      while X >= 1.0 loop
         N := N + 1;
         X := Long_Float'Floor (X / 2.0**32);
      end loop;
      declare
         M : Mag (1 .. N);
      begin
         X := abs D;
         for K in 1 .. N loop
            declare
               Q : constant Long_Float := Long_Float'Floor (X / 2.0**32);
            begin
               M (K) := Unsigned_32 (X - Q * 2.0**32);
               X := Q;
            end;
         end loop;
         return Of_Mag (M, D < 0.0);
      end;
   end From_Double;

   function Bit_Length (A : Big) return Natural is (Bits_Of (A.M));

   function To_Double (B : Big) return Long_Float is
      N : constant Natural := Bits_Of (B.M);
      R : Long_Float;
   begin
      if N = 0 then
         return 0.0;
      end if;
      if N <= 64 then
         declare
            U : Unsigned_64 := 0;
         begin
            for K in reverse B.M'Range loop
               U := Shift_Left (U, 32) or Unsigned_64 (B.M (K));
            end loop;
            if N <= 53 then
               R := Long_Float (U);
            else
               --  Round to 53 bits, ties to even.
               declare
                  Drop : constant Natural := N - 53;
                  Top  : Unsigned_64 := Shift_Right (U, Drop);
                  Rest : constant Unsigned_64 := U and (Shift_Left (1, Drop) - 1);
                  Half : constant Unsigned_64 := Shift_Left (1, Drop - 1);
               begin
                  if Rest > Half or else (Rest = Half and then (Top and 1) = 1) then
                     Top := Top + 1;
                  end if;
                  R := Long_Float'Scaling (Long_Float (Top), Drop);
               end;
            end if;
         end;
      else
         if N > 1024 then
            return (if B.Neg then -Long_Float'Last * 2.0 else Long_Float'Last * 2.0);
         end if;
         declare
            Drop  : constant Natural := N - 53;
            Top_M : constant Mag := Shr_Mag (B.M, Drop);
            Top   : Unsigned_64 := 0;
            Half_Bit : constant Boolean := Bit (B.M, Drop - 1);
            Sticky   : Boolean := False;
         begin
            for K in reverse Top_M'Range loop
               Top := Shift_Left (Top, 32) or Unsigned_64 (Top_M (K));
            end loop;
            for K in 0 .. Drop - 2 loop
               if Bit (B.M, K) then
                  Sticky := True;
                  exit;
               end if;
            end loop;
            if Half_Bit and then (Sticky or else (Top and 1) = 1) then
               Top := Top + 1;
            end if;
            if Drop + Bits_Of ([Unsigned_32 (Top and 16#FFFF_FFFF#), Unsigned_32 (Shift_Right (Top, 32))]) > 1024 then
               return (if B.Neg then -Long_Float'Last * 2.0 else Long_Float'Last * 2.0);
            end if;
            R := Long_Float'Scaling (Long_Float (Top), Drop);
         end;
      end if;
      return (if B.Neg then -R else R);
   end To_Double;

   function Compare (A, B : Big) return Integer is
   begin
      if A.Neg /= B.Neg then
         return (if A.Neg then -1 else 1);
      end if;
      declare
         C : constant Integer := Cmp_Mag (A.M, B.M);
      begin
         return (if A.Neg then -C else C);
      end;
   end Compare;

   function Compare (A : Big; D : Long_Float) return Integer is
      F : constant Long_Float := Long_Float'Floor (D);
   begin
      if D > Long_Float'Last then
         return -1;
      elsif D < -Long_Float'Last then
         return 1;
      end if;
      declare
         C : constant Integer := Compare (A, From_Double (F));
      begin
         if C /= 0 then
            return C;
         end if;
         return (if F < D then -1 else 0);
      end;
   end Compare;

   function "-" (A : Big) return Big is
     (Len => A.Len, Neg => not A.Neg and then A.Len > 0, M => A.M);

   function "+" (A, B : Big) return Big is
   begin
      if A.Neg = B.Neg then
         return Of_Mag (Add_Mag (A.M, B.M), A.Neg);
      end if;
      case Cmp_Mag (A.M, B.M) is
         when 0 => return Zero;
         when 1 => return Of_Mag (Sub_Mag (A.M, B.M), A.Neg);
         when others => return Of_Mag (Sub_Mag (B.M, A.M), B.Neg);
      end case;
   end "+";

   function "-" (A, B : Big) return Big is (A + (-B));

   function "*" (A, B : Big) return Big is (Of_Mag (Mul_Mag (A.M, B.M), A.Neg /= B.Neg));

   function Quot (A, B : Big) return Big is
      Q : Mag (1 .. A.Len);
      R : Mag (1 .. B.Len);
      QL, RL : Natural;
   begin
      Div_Mag (A.M, B.M, Q, QL, R, RL);
      return Of_Mag (Q (1 .. QL), A.Neg /= B.Neg);
   end Quot;

   function Remainder (A, B : Big) return Big is
      Q : Mag (1 .. A.Len);
      R : Mag (1 .. B.Len);
      QL, RL : Natural;
   begin
      Div_Mag (A.M, B.M, Q, QL, R, RL);
      return Of_Mag (R (1 .. RL), A.Neg);
   end Remainder;

   function Power (A : Big; E : Natural) return Big is
   begin
      if E = 0 then
         return Make (1);
      end if;
      declare
         Half : constant Big := Power (A, E / 2);
         Sq   : constant Big := Half * Half;
      begin
         return (if E mod 2 = 1 then Sq * A else Sq);
      end;
   end Power;

   function Shift (A : Big; N : Long_Long_Integer) return Big is
   begin
      if N >= 0 then
         return Of_Mag (Shl_Mag (A.M, Natural (N)), A.Neg);
      end if;
      declare
         K : constant Natural := Natural (Long_Long_Integer'Min (-N, Long_Long_Integer (Natural'Last)));
         R : constant Big := Of_Mag (Shr_Mag (A.M, K), A.Neg);
      begin
         if A.Neg then
            --  Floor: one less when a one bit was shifted out.
            for J in 0 .. Natural'Min (K, Bits_Of (A.M)) - 1 loop
               if Bit (A.M, J) then
                  return R - Make (1);
               end if;
            end loop;
         end if;
         return R;
      end;
   end Shift;

   --  Two's complement in N limbs.
   function Twos (A : Big; N : Natural) return Mag is
      R : Mag (1 .. N) := [others => 0];
   begin
      for K in 1 .. Natural'Min (N, A.Len) loop
         R (K) := A.M (K);
      end loop;
      if A.Neg then
         declare
            Carry : Unsigned_64 := 1;
         begin
            for K in R'Range loop
               declare
                  X : constant Unsigned_64 := Unsigned_64 (not R (K)) + Carry;
               begin
                  R (K) := Unsigned_32 (X and 16#FFFF_FFFF#);
                  Carry := Shift_Right (X, 32);
               end;
            end loop;
         end;
      end if;
      return R;
   end Twos;

   function From_Twos (R : Mag) return Big is
   begin
      if R'Length > 0 and then (R (R'Last) and 16#8000_0000#) /= 0 then
         declare
            M     : Mag := R;
            Carry : Unsigned_64 := 1;
         begin
            for K in M'Range loop
               declare
                  X : constant Unsigned_64 := Unsigned_64 (not M (K)) + Carry;
               begin
                  M (K) := Unsigned_32 (X and 16#FFFF_FFFF#);
                  Carry := Shift_Right (X, 32);
               end;
            end loop;
            return Of_Mag (M, True);
         end;
      end if;
      return Of_Mag (R, False);
   end From_Twos;

   type Bit_Op is (Op_And, Op_Or, Op_Xor);

   function Bitwise (A, B : Big; Op : Bit_Op) return Big is
      N  : constant Natural := Natural'Max (A.Len, B.Len) + 1;
      X  : constant Mag := Twos (A, N);
      Y  : constant Mag := Twos (B, N);
      R  : Mag (1 .. N);
   begin
      for K in R'Range loop
         R (K) := (case Op is
                      when Op_And => X (K) and Y (K),
                      when Op_Or => X (K) or Y (K),
                      when Op_Xor => X (K) xor Y (K));
      end loop;
      return From_Twos (R);
   end Bitwise;

   function "and" (A, B : Big) return Big is (Bitwise (A, B, Op_And));
   function "or" (A, B : Big) return Big is (Bitwise (A, B, Op_Or));
   function "xor" (A, B : Big) return Big is (Bitwise (A, B, Op_Xor));
   function "not" (A : Big) return Big is ((-A) - Make (1));

   function As_Uint_N (Bits : Natural; A : Big) return Big is
      N : constant Natural := Bits / 32 + 1;
   begin
      if not A.Neg and then Bits >= Bit_Length (A) then
         return A;                     --  (however many bits are asked for)
      end if;
      declare
         R : Mag := Twos (A, Natural'Max (N, A.Len + 1));
      begin
         for K in 0 .. R'Length * 32 - 1 loop
            if K >= Bits then
               R (R'First + K / 32) := R (R'First + K / 32) and not Shift_Left (Unsigned_32'(1), K mod 32);
            end if;
         end loop;
         return Of_Mag (R, False);
      end;
   end As_Uint_N;

   function As_Int_N (Bits : Natural; A : Big) return Big is
   begin
      if Bits = 0 then
         return Zero;
      elsif Bits > Bit_Length (A) then
         return A;
      end if;
      declare
         U : constant Big := As_Uint_N (Bits, A);
      begin
         if Bit (U.M, Bits - 1) then
            return U - Shift (Make (1), Long_Long_Integer (Bits));
         end if;
         return U;
      end;
   end As_Int_N;

   function Image (A : Big; Radix : Positive := 10) return String is
      Digit_Chars : constant String := "0123456789abcdefghijklmnopqrstuvwxyz";
   begin
      if A.Len = 0 then
         return "0";
      end if;
      declare
         Buf : String (1 .. A.Len * 32 + 1);
         N   : Natural := 0;
         M   : Mag (1 .. A.Len) := A.M;
         L   : Natural := A.Len;
      begin
         while L > 0 loop
            declare
               Q : Mag (1 .. L);
               R : Unsigned_32;
            begin
               Div_Small (M (1 .. L), Unsigned_32 (Radix), Q, R);
               N := N + 1;
               Buf (N) := Digit_Chars (Natural (R) + 1);
               M (1 .. L) := Q;
               while L > 0 and then M (L) = 0 loop
                  L := L - 1;
               end loop;
            end;
         end loop;
         declare
            Out_S : String (1 .. N + (if A.Neg then 1 else 0));
            P     : Natural := 0;
         begin
            if A.Neg then
               P := 1;
               Out_S (1) := '-';
            end if;
            for K in reverse 1 .. N loop
               P := P + 1;
               Out_S (P) := Buf (K);
            end loop;
            return Out_S;
         end;
      end;
   end Image;

   --  Digits D in Radix, no sign or prefix; Ok False on a bad digit.
   function Digits_Of (D : Unit_Array; Radix : Positive; Ok : out Boolean; Underscores : Boolean := False)
     return Big
   is
      R    : Mag (1 .. D'Length / 8 + 2) := [others => 0];
      Used : Natural := 0;
   begin
      Ok := D'Length > 0;
      for C of D loop
         declare
            V : constant Integer :=
              (if C in 48 .. 57 then Integer (C) - 48
               elsif C in 97 .. 122 then Integer (C) - 87
               elsif C in 65 .. 90 then Integer (C) - 55
               else 99);
         begin
            if Underscores and then C = Character'Pos ('_') then
               null;
            elsif V >= Radix then
               Ok := False;
               return Zero;
            else
               --  R := R * Radix + V
               declare
                  Carry : Unsigned_64 := Unsigned_64 (V);
               begin
                  for K in 1 .. Used loop
                     declare
                        T : constant Unsigned_64 := Unsigned_64 (R (K)) * Unsigned_64 (Radix) + Carry;
                     begin
                        R (K) := Unsigned_32 (T and 16#FFFF_FFFF#);
                        Carry := Shift_Right (T, 32);
                     end;
                  end loop;
                  if Carry /= 0 then
                     Used := Used + 1;
                     R (Used) := Unsigned_32 (Carry);
                  end if;
               end;
            end if;
         end;
      end loop;
      return Of_Mag (R (1 .. Used), False);
   end Digits_Of;

   function Parse (S : Unit_Array; Ok : out Boolean) return Big is
      F : Natural := S'First;
      L : Natural := S'Last;

      function Space (C : Code_Unit) return Boolean is
        (C in 9 .. 13 | 32 | 160 | 16#1680# | 16#2000# .. 16#200A# | 16#2028# | 16#2029# | 16#202F# | 16#205F#
           | 16#3000# | 16#FEFF#);
   begin
      while F <= L and then Space (S (F)) loop
         F := F + 1;
      end loop;
      while L >= F and then Space (S (L)) loop
         L := L - 1;
      end loop;
      if F > L then
         Ok := True;
         return Zero;
      end if;
      if L > F and then S (F) = 48 and then S (F + 1) in 120 | 88 | 111 | 79 | 98 | 66 then
         return Digits_Of (S (F + 2 .. L), (case S (F + 1) is when 120 | 88 => 16, when 111 | 79 => 8,
                                              when others => 2), Ok);
      end if;
      declare
         Neg : constant Boolean := S (F) = Character'Pos ('-');
      begin
         if S (F) in Character'Pos ('-') | Character'Pos ('+') then
            F := F + 1;
         end if;
         declare
            B : constant Big := Digits_Of (S (F .. L), 10, Ok);
         begin
            return (if Ok and then Neg then -B else B);
         end;
      end;
   end Parse;

   function Literal (S : String) return Big is
      U     : Unit_Array (1 .. S'Length);
      Radix : Positive := 10;
      F     : Positive := 1;
      Ok    : Boolean;
   begin
      for K in S'Range loop
         U (K - S'First + 1) := Character'Pos (S (K));
      end loop;
      if U'Length > 2 and then U (1) = 48 and then U (2) in 120 | 88 | 111 | 79 | 98 | 66 then
         Radix := (case U (2) is when 120 | 88 => 16, when 111 | 79 => 8, when others => 2);
         F := 3;
      end if;
      return Digits_Of (U (F .. U'Last), Radix, Ok, Underscores => True);
   end Literal;

   function Hash (A : Big) return Unsigned_64 is
      H : Unsigned_64 := (if A.Neg then 16#9E37_79B9_7F4A_7C15# else 16#C2B2_AE3D_27D4_EB4F#);
   begin
      for L of A.M loop
         H := (H xor Unsigned_64 (L)) * 16#0000_0100_0000_01B3#;
      end loop;
      return H;
   end Hash;

end Interpres.Bignum;
