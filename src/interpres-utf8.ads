--  UTF-8, as the Unicode Standard defines it (version 15, section 3.9):
--  table 3-6 gives a scalar value's bytes, table 3-7 the well-formed
--  sequences. Both are written here as they are printed, and Decode is
--  proved to agree with them: it accepts exactly the sequences of table
--  3-7, and what it gives back is the one scalar value whose bytes,
--  by table 3-6, they are.
package Interpres.UTF8 with SPARK_Mode, Pure is

   subtype Code_Point is Natural range 0 .. 16#10FFFF#;
   subtype Scalar is Code_Point
   with Static_Predicate => Scalar in 0 .. 16#D7FF# | 16#E000# .. 16#10FFFF#;

   --  Table 3-6: the number of bytes, and each byte.
   function Length_Of (C : Scalar) return Positive is
     (if C < 16#80# then 1 elsif C < 16#800# then 2 elsif C < 16#1_0000# then 3 else 4)
   with Post => Length_Of'Result <= 4;

   function Byte_Of (C : Scalar; K : Positive) return Byte is
     (case Length_Of (C) is
         when 1 => Byte (C),
         when 2 => (if K = 1 then Byte (16#C0# + C / 64) else Byte (16#80# + C mod 64)),
         when 3 => (if K = 1 then Byte (16#E0# + C / 4096)
                    elsif K = 2 then Byte (16#80# + C / 64 mod 64)
                    else Byte (16#80# + C mod 64)),
         when others => (if K = 1 then Byte (16#F0# + C / 262_144)
                         elsif K = 2 then Byte (16#80# + C / 4096 mod 64)
                         elsif K = 3 then Byte (16#80# + C / 64 mod 64)
                         else Byte (16#80# + C mod 64)))
   with Pre => K <= Length_Of (C);

   --  Table 3-7: the well-formed sequence starting at S (I), if any, and
   --  its length (0 for none).
   function In_Range (S : Byte_Array; I : Integer; Lo, Hi : Byte) return Boolean is
     (I in S'Range and then S (I) in Lo .. Hi);

   function Form_Length (S : Byte_Array; I : Positive) return Natural is
     (if not (I in S'Range) then 0
      elsif S (I) <= 16#7F# then 1
      elsif S (I) in 16#C2# .. 16#DF# then (if In_Range (S, I + 1, 16#80#, 16#BF#) then 2 else 0)
      elsif S (I) = 16#E0# then
        (if In_Range (S, I + 1, 16#A0#, 16#BF#) and then In_Range (S, I + 2, 16#80#, 16#BF#) then 3 else 0)
      elsif S (I) in 16#E1# .. 16#EC# | 16#EE# .. 16#EF# then
        (if In_Range (S, I + 1, 16#80#, 16#BF#) and then In_Range (S, I + 2, 16#80#, 16#BF#) then 3 else 0)
      elsif S (I) = 16#ED# then
        (if In_Range (S, I + 1, 16#80#, 16#9F#) and then In_Range (S, I + 2, 16#80#, 16#BF#) then 3 else 0)
      elsif S (I) = 16#F0# then
        (if In_Range (S, I + 1, 16#90#, 16#BF#) and then In_Range (S, I + 2, 16#80#, 16#BF#)
            and then In_Range (S, I + 3, 16#80#, 16#BF#) then 4 else 0)
      elsif S (I) in 16#F1# .. 16#F3# then
        (if In_Range (S, I + 1, 16#80#, 16#BF#) and then In_Range (S, I + 2, 16#80#, 16#BF#)
            and then In_Range (S, I + 3, 16#80#, 16#BF#) then 4 else 0)
      elsif S (I) = 16#F4# then
        (if In_Range (S, I + 1, 16#80#, 16#8F#) and then In_Range (S, I + 2, 16#80#, 16#BF#)
            and then In_Range (S, I + 3, 16#80#, 16#BF#) then 4 else 0)
      else 0)
   with Pre  => S'Last < Positive'Last - 4,
        Post => Form_Length'Result <= 4;

   --  S (I .. I + Length_Of (C) - 1) are C's bytes.
   function Encodes (S : Byte_Array; I : Positive; C : Scalar) return Boolean is
     (I in S'Range and then Length_Of (C) - 1 <= S'Last - I
      and then (for all K in 1 .. Length_Of (C) => S (I + K - 1) = Byte_Of (C, K)))
   with Pre => S'Last < Positive'Last - 4;

   --  The scalar value at S (I), and its length; Length 0 where table 3-7
   --  has no sequence there.
   procedure Decode (S : Byte_Array; I : Positive; C : out Scalar; Length : out Natural)
   with Pre  => S'Last < Positive'Last - 4,
        Post => Length = Form_Length (S, I)
                and then (if Length > 0 then Length = Length_Of (C) and then Encodes (S, I, C) else C = 0);

   --  Every scalar value's bytes are well formed: table 3-6 makes only
   --  what table 3-7 accepts.
   procedure Lemma_Encoding_Well_Formed (S : Byte_Array; I : Positive; C : Scalar)
   with Ghost, Global => null,
        Pre  => S'Last < Positive'Last - 4 and then Encodes (S, I, C),
        Post => Form_Length (S, I) = Length_Of (C);

   --  And one sequence is the bytes of one scalar value only.
   procedure Lemma_Encoding_Unique (S : Byte_Array; I : Positive; C, D : Scalar)
   with Ghost, Global => null,
        Pre  => S'Last < Positive'Last - 4 and then Encodes (S, I, C) and then Encodes (S, I, D),
        Post => C = D;

end Interpres.UTF8;
