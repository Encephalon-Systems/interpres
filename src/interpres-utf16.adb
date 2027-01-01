package body Interpres.UTF16 with SPARK_Mode is

   procedure Append (U : in out Unit_Array; Count : in out Natural; C : Code_Point) is
   begin
      for K in 1 .. Units_Of (C) loop
         pragma Loop_Invariant (U (1 .. Count'Loop_Entry) = U'Loop_Entry (1 .. Count'Loop_Entry)
                                and then Count = Count'Loop_Entry + K - 1
                                and then (for all J in 1 .. K - 1 => U (Count'Loop_Entry + J) = Unit_Of (C, J)));
         Count := Count + 1;
         U (Count) := Unit_Of (C, K);
      end loop;
   end Append;

end Interpres.UTF16;
