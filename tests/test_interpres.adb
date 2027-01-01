with Ada.Text_IO;      use Ada.Text_IO;
with Ada.Command_Line;
with Interpres;        use Interpres;
with Interpres.UTF8;   use Interpres.UTF8;
with Interpres.Characters;
with Interpres.Unicode_Tables;

procedure Test_Interpres is
   Failures : Natural := 0;

   procedure Expect (Good : Boolean; What : String) is
   begin
      if not Good then
         Failures := Failures + 1;
         if Failures <= 20 then
            Put_Line ("FAIL: " & What);
         end if;
      end if;
   end Expect;

   --  Every scalar value: its bytes decode to it, and are well formed.
   procedure Test_Round_Trip is
      Count : Natural := 0;
   begin
      for V in Code_Point loop
         if V in Scalar then
            declare
               S   : Byte_Array (1 .. 4) := [others => 0];
               C   : Scalar;
               Len : Natural;
            begin
               for K in 1 .. Length_Of (V) loop
                  S (K) := Byte_Of (V, K);
               end loop;
               Decode (S (1 .. Length_Of (V)), 1, C, Len);
               Expect (Len = Length_Of (V) and then C = V, "round trip" & V'Image);
               Count := Count + 1;
            end;
         end if;
      end loop;
      Put_Line ("scalar values round trip:" & Count'Image);
   end Test_Round_Trip;

   --  Every sequence of one to three bytes, against the rules written a
   --  second way: the value its bits give, and whether that value is the
   --  shortest form of a scalar value (the definition table 3-7 tabulates).
   procedure Test_Short_Sequences is
      Accepted : Natural := 0;

      function Expected (S : Byte_Array) return Natural is
         B1 : constant Natural := Natural (S (S'First));
         N  : constant Natural :=
           (if B1 < 16#80# then 1 elsif B1 / 32 = 6 then 2 elsif B1 / 16 = 14 then 3
            elsif B1 / 8 = 30 then 4 else 0);
         V  : Natural;
      begin
         if N = 0 or else N > S'Length then
            return 0;
         end if;
         V := (case N is when 1 => B1, when 2 => B1 mod 32, when 3 => B1 mod 16, when others => B1 mod 8);
         for K in 2 .. N loop
            if Natural (S (S'First + K - 1)) / 64 /= 2 then
               return 0;
            end if;
            V := V * 64 + Natural (S (S'First + K - 1)) mod 64;
         end loop;
         if V > 16#10FFFF# or else V in 16#D800# .. 16#DFFF#
           or else (N = 2 and then V < 16#80#) or else (N = 3 and then V < 16#800#)
           or else (N = 4 and then V < 16#1_0000#)
         then
            return 0;
         end if;
         return N;
      end Expected;
   begin
      for B1 in Byte loop
         for B2 in Byte loop
            for B3 in Byte loop
               declare
                  S   : constant Byte_Array (1 .. 3) := [B1, B2, B3];
                  C   : Scalar;
                  Len : Natural;
               begin
                  Decode (S, 1, C, Len);
                  Expect (Len = Expected (S), "sequence" & B1'Image & B2'Image & B3'Image);
                  if Len > 0 then
                     Accepted := Accepted + 1;
                  end if;
               end;
            end loop;
         end loop;
      end loop;
      Put_Line ("three-byte windows checked: 16777216, of which accepted:" & Accepted'Image);
   end Test_Short_Sequences;

   --  What Interpres.Characters assumes of the generated tables: each in
   --  order, its ranges apart. And the search agrees with membership at
   --  every code point.
   procedure Test_Tables is
      use Interpres.Characters;
      use Interpres.Unicode_Tables;
      Checked : Natural := 0;
   begin
      Expect (Sorted (ID_Start), "ID_Start sorted");
      Expect (Sorted (ID_Continue), "ID_Continue sorted");
      Expect (Sorted (Space_Separator), "Space_Separator sorted");
      --  Membership is a scan of the whole table, so not at every code
      --  point: at each range's ends and either side of them, and at every
      --  61st point besides.
      declare
         procedure At_Point (P : Integer) is
         begin
            if P in Code_Point then
               Expect (In_Table (P, ID_Start) = Member (P, ID_Start), "ID_Start search at" & P'Image);
               Expect (In_Table (P, ID_Continue) = Member (P, ID_Continue), "ID_Continue search at" & P'Image);
               Checked := Checked + 1;
            end if;
         end At_Point;
         procedure Edges (T : Range_Table) is
         begin
            for R of T loop
               At_Point (R.First - 1);
               At_Point (R.First);
               At_Point (R.Last);
               At_Point (R.Last + 1);
            end loop;
         end Edges;
         P : Natural := 0;
      begin
         Edges (ID_Start);
         Edges (ID_Continue);
         while P <= Code_Point'Last loop
            At_Point (P);
            P := P + 61;
         end loop;
      end;
      Put_Line ("tables sorted; searches checked at" & Checked'Image & " points");
      --  What Lemma_Start_Is_Part assumes: every ID_Start range lies within
      --  ID_Continue's ranges (walked across them, which are in order),
      --  and $ and _ are parts.
      for R of ID_Start loop
         declare
            P     : Natural := R.First;
            Found : Boolean := True;
         begin
            while P <= R.Last and then Found loop
               Found := False;
               for Q of ID_Continue loop
                  if P in Q.First .. Q.Last then
                     P := Q.Last + 1;
                     Found := True;
                     exit;
                  end if;
               end loop;
            end loop;
            Expect (Found, "ID_Start range not in ID_Continue at" & R.First'Image);
         end;
      end loop;
      Expect (Identifier_Part (16#24#) and then Identifier_Part (16#5F#), "$ and _ are parts");
      Put_Line ("ID_Start lies within ID_Continue");
   end Test_Tables;

begin
   Test_Round_Trip;
   Test_Short_Sequences;
   Test_Tables;
   if Failures = 0 then
      Put_Line ("all passed");
   else
      Put_Line ("failures:" & Failures'Image);
      Ada.Command_Line.Set_Exit_Status (1);
   end if;
end Test_Interpres;
