package body Interpres.Characters with SPARK_Mode is

   function In_Table (C : Code_Point; T : Range_Table) return Boolean is
      Lo : Positive := T'First;
      Hi : Integer := T'Last;
   begin
      --  The range holding C, if any, is among T (Lo .. Hi).
      while Lo <= Hi loop
         pragma Loop_Invariant (Lo in T'First .. T'Last + 1 and then Hi in T'First - 1 .. T'Last);
         pragma Loop_Invariant (for all K in T'First .. Lo - 1 => T (K).Last < C);
         pragma Loop_Invariant (for all K in Hi + 1 .. T'Last => C < T (K).First);
         pragma Loop_Variant (Decreases => Hi - Lo);
         declare
            Mid : constant Positive := Lo + (Hi - Lo) / 2;
         begin
            if C < T (Mid).First then
               Hi := Mid - 1;
            elsif C > T (Mid).Last then
               Lo := Mid + 1;
            else
               return True;
            end if;
         end;
      end loop;
      return False;
   end In_Table;

   function White_Space (C : Code_Point) return Boolean is
   begin
      pragma Assume (Sorted (Space_Separator));
      return C in 16#09# | 16#0B# | 16#0C# | 16#FEFF# or else In_Table (C, Space_Separator);
   end White_Space;

   --  ASCII is most of every source text: answered without the table.
   function Identifier_Start (C : Code_Point) return Boolean is
   begin
      if C < 16#80# then
         return C in 16#24# | 16#5F# | 16#41# .. 16#5A# | 16#61# .. 16#7A#;
      end if;
      pragma Assume (Sorted (ID_Start));
      return C in 16#24# | 16#5F# or else In_Table (C, ID_Start);
   end Identifier_Start;

   function Identifier_Part (C : Code_Point) return Boolean is
   begin
      if C < 16#80# then
         return C in 16#24# | 16#5F# | 16#30# .. 16#39# | 16#41# .. 16#5A# | 16#61# .. 16#7A#;
      end if;
      pragma Assume (Sorted (ID_Continue));
      return C in 16#24# | 16#200C# | 16#200D# or else In_Table (C, ID_Continue);
   end Identifier_Part;

   procedure Lemma_Start_Is_Part (C : Code_Point) is
   begin
      pragma Assume (if Is_Identifier_Start (C) then Is_Identifier_Part (C));
   end Lemma_Start_Is_Part;

end Interpres.Characters;
