package body Interpres.UTF8 with SPARK_Mode is

   --  A continuation byte's six bits.
   function Low (B : Byte) return Natural is (Natural (B) - 16#80#)
   with Pre => B in 16#80# .. 16#BF#, Post => Low'Result in 0 .. 63;

   procedure Decode (S : Byte_Array; I : Positive; C : out Scalar; Length : out Natural) is
   begin
      Length := Form_Length (S, I);
      C := 0;
      case Length is
         when 1 =>
            C := Natural (S (I));
         when 2 =>
            declare
               A : constant Natural := Natural (S (I)) - 16#C0#;
               B : constant Natural := Low (S (I + 1));
            begin
               pragma Assert (A in 2 .. 31);
               C := A * 64 + B;
               pragma Assert (C / 64 = A and then C mod 64 = B);
            end;
         when 3 =>
            declare
               A : constant Natural := Natural (S (I)) - 16#E0#;
               B : constant Natural := Low (S (I + 1));
               D : constant Natural := Low (S (I + 2));
               V : constant Natural := A * 4096 + B * 64 + D;
            begin
               pragma Assert (V / 4096 = A and then V / 64 mod 64 = B and then V mod 64 = D);
               pragma Assert (V in 16#800# .. 16#FFFF#);
               pragma Assert (V not in 16#D800# .. 16#DFFF#);
               C := V;
            end;
         when 4 =>
            declare
               A : constant Natural := Natural (S (I)) - 16#F0#;
               B : constant Natural := Low (S (I + 1));
               D : constant Natural := Low (S (I + 2));
               E : constant Natural := Low (S (I + 3));
               V : constant Natural := A * 262_144 + B * 4096 + D * 64 + E;
            begin
               pragma Assert (V / 262_144 = A and then V / 4096 mod 64 = B and then V / 64 mod 64 = D
                              and then V mod 64 = E);
               pragma Assert (V in 16#1_0000# .. 16#10_FFFF#);
               C := V;
            end;
         when others =>
            null;
      end case;
   end Decode;

   --  Table 3-6's bytes, range by range, against table 3-7's rows. Each
   --  byte is first named as Encodes gives it, then as Byte_Of makes it.
   procedure Lemma_Encoding_Well_Formed (S : Byte_Array; I : Positive; C : Scalar) is
   begin
      pragma Assert (S (I) = Byte_Of (C, 1));
      if C < 16#80# then
         pragma Assert (S (I) <= 16#7F#);
      elsif C < 16#800# then
         pragma Assert (S (I + 1) = Byte_Of (C, 2));
         pragma Assert (Byte_Of (C, 2) = Byte (16#80# + C mod 64));
         pragma Assert (C / 64 in 2 .. 31);
         pragma Assert (S (I) in 16#C2# .. 16#DF#);
         pragma Assert (S (I + 1) in 16#80# .. 16#BF#);
      elsif C < 16#1_0000# then
         pragma Assert (S (I + 1) = Byte_Of (C, 2));
         pragma Assert (S (I + 2) = Byte_Of (C, 3));
         pragma Assert (Byte_Of (C, 2) = Byte (16#80# + C / 64 mod 64));
         pragma Assert (Byte_Of (C, 3) = Byte (16#80# + C mod 64));
         pragma Assert (S (I + 2) in 16#80# .. 16#BF#);
         if C < 16#1000# then
            pragma Assert (C / 64 in 32 .. 63);
            pragma Assert (C / 64 mod 64 = C / 64);
            pragma Assert (S (I) = 16#E0# and then S (I + 1) in 16#A0# .. 16#BF#);
         elsif C < 16#D000# then
            pragma Assert (S (I) in 16#E1# .. 16#EC# and then S (I + 1) in 16#80# .. 16#BF#);
         elsif C < 16#E000# then
            pragma Assert (C <= 16#D7FF#);
            pragma Assert (C / 64 in 832 .. 863);
            pragma Assert (C / 64 mod 64 = C / 64 - 832);
            pragma Assert (S (I) = 16#ED# and then S (I + 1) in 16#80# .. 16#9F#);
         else
            pragma Assert (S (I) in 16#EE# .. 16#EF# and then S (I + 1) in 16#80# .. 16#BF#);
         end if;
      else
         pragma Assert (S (I + 1) = Byte_Of (C, 2));
         pragma Assert (S (I + 2) = Byte_Of (C, 3));
         pragma Assert (S (I + 3) = Byte_Of (C, 4));
         pragma Assert (Byte_Of (C, 2) = Byte (16#80# + C / 4096 mod 64));
         pragma Assert (Byte_Of (C, 3) = Byte (16#80# + C / 64 mod 64));
         pragma Assert (Byte_Of (C, 4) = Byte (16#80# + C mod 64));
         pragma Assert (S (I + 2) in 16#80# .. 16#BF# and then S (I + 3) in 16#80# .. 16#BF#);
         if C < 16#4_0000# then
            pragma Assert (C / 4096 in 16 .. 63);
            pragma Assert (C / 4096 mod 64 = C / 4096);
            pragma Assert (S (I) = 16#F0# and then S (I + 1) in 16#90# .. 16#BF#);
         elsif C < 16#10_0000# then
            pragma Assert (S (I) in 16#F1# .. 16#F3# and then S (I + 1) in 16#80# .. 16#BF#);
         else
            pragma Assert (C / 4096 in 256 .. 271);
            pragma Assert (C / 4096 mod 64 = C / 4096 - 256);
            pragma Assert (S (I) = 16#F4# and then S (I + 1) in 16#80# .. 16#8F#);
         end if;
      end if;
   end Lemma_Encoding_Well_Formed;

   --  The lead byte fixes the length, and the bytes then spell the value:
   --  each byte gives one six-bit group (or the lead's few), equal in C
   --  and D, and a value is its groups.
   procedure Lemma_Encoding_Unique (S : Byte_Array; I : Positive; C, D : Scalar) is
   begin
      Lemma_Encoding_Well_Formed (S, I, C);
      Lemma_Encoding_Well_Formed (S, I, D);
      pragma Assert (Length_Of (C) = Length_Of (D));
      pragma Assert (Byte_Of (C, 1) = S (I) and then Byte_Of (D, 1) = S (I));
      case Length_Of (C) is
         when 1 =>
            pragma Assert (C = Natural (S (I)) and then D = Natural (S (I)));
         when 2 =>
            pragma Assert (Byte_Of (C, 2) = S (I + 1) and then Byte_Of (D, 2) = S (I + 1));
            pragma Assert (C / 64 = D / 64);
            pragma Assert (C mod 64 = D mod 64);
            pragma Assert (C = (C / 64) * 64 + C mod 64);
            pragma Assert (D = (D / 64) * 64 + D mod 64);
         when 3 =>
            pragma Assert (Byte_Of (C, 2) = S (I + 1) and then Byte_Of (D, 2) = S (I + 1));
            pragma Assert (Byte_Of (C, 3) = S (I + 2) and then Byte_Of (D, 3) = S (I + 2));
            pragma Assert (C / 4096 = D / 4096);
            pragma Assert (C / 64 mod 64 = D / 64 mod 64);
            pragma Assert (C mod 64 = D mod 64);
            pragma Assert (C / 64 = (C / 4096) * 64 + C / 64 mod 64);
            pragma Assert (D / 64 = (D / 4096) * 64 + D / 64 mod 64);
            pragma Assert (C / 64 = D / 64);
            pragma Assert (C = (C / 64) * 64 + C mod 64);
            pragma Assert (D = (D / 64) * 64 + D mod 64);
         when others =>
            pragma Assert (Byte_Of (C, 2) = S (I + 1) and then Byte_Of (D, 2) = S (I + 1));
            pragma Assert (Byte_Of (C, 3) = S (I + 2) and then Byte_Of (D, 3) = S (I + 2));
            pragma Assert (Byte_Of (C, 4) = S (I + 3) and then Byte_Of (D, 4) = S (I + 3));
            pragma Assert (C / 262_144 = D / 262_144);
            pragma Assert (C / 4096 mod 64 = D / 4096 mod 64);
            pragma Assert (C / 64 mod 64 = D / 64 mod 64);
            pragma Assert (C mod 64 = D mod 64);
            pragma Assert (C / 4096 = (C / 262_144) * 64 + C / 4096 mod 64);
            pragma Assert (D / 4096 = (D / 262_144) * 64 + D / 4096 mod 64);
            pragma Assert (C / 4096 = D / 4096);
            pragma Assert (C / 64 = (C / 4096) * 64 + C / 64 mod 64);
            pragma Assert (D / 64 = (D / 4096) * 64 + D / 64 mod 64);
            pragma Assert (C / 64 = D / 64);
            pragma Assert (C = (C / 64) * 64 + C mod 64);
            pragma Assert (D = (D / 64) * 64 + D mod 64);
      end case;
   end Lemma_Encoding_Unique;

end Interpres.UTF8;
