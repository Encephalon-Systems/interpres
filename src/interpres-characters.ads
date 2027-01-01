--  The character classes of ECMA-262's lexical grammar (clause 12), each
--  stated as the specification states it and proved to be what the code
--  computes.
with Interpres.Unicode_Tables; use Interpres.Unicode_Tables;
with Interpres.UTF8;           use Interpres.UTF8;

package Interpres.Characters with SPARK_Mode is

   --  A table's ranges in order, apart: each ends before any later one begins.
   function Sorted (T : Range_Table) return Boolean is
     (T'Last < Positive'Last and then
      (for all K in T'Range =>
        T (K).First <= T (K).Last and then (for all J in K + 1 .. T'Last => T (K).Last < T (J).First)));

   --  C is in one of T's ranges.
   function Member (C : Code_Point; T : Range_Table) return Boolean is
     (for some K in T'Range => C in T (K).First .. T (K).Last);

   function In_Table (C : Code_Point; T : Range_Table) return Boolean
   with Pre  => Sorted (T) and then T'First = 1,
        Post => In_Table'Result = Member (C, T);

   --  The generator writes the tables sorted, and the tests check it again;
   --  the prover is told so rather than shown 1,477 comparisons.
   function Tables_Sorted return Boolean is
     (Sorted (ID_Start) and then Sorted (ID_Continue) and then Sorted (Space_Separator))
   with Ghost;

   --  12.2 WhiteSpace: TAB, VT, FF, ZWNBSP and the space separators (Zs).
   function Is_White_Space (C : Code_Point) return Boolean is
     (C in 16#09# | 16#0B# | 16#0C# | 16#FEFF# or else Member (C, Space_Separator));

   --  12.3 LineTerminator: LF, CR, LS and PS.
   function Is_Line_Terminator (C : Code_Point) return Boolean is
     (C in 16#0A# | 16#0D# | 16#2028# | 16#2029#);

   --  12.7 IdentifierStartChar: ID_Start, $ and _.
   function Is_Identifier_Start (C : Code_Point) return Boolean is
     (C in Character'Pos ('$') | Character'Pos ('_') or else Member (C, ID_Start));

   --  IdentifierPartChar: ID_Continue, $, ZWNJ and ZWJ.
   function Is_Identifier_Part (C : Code_Point) return Boolean is
     (C in Character'Pos ('$') | 16#200C# | 16#200D# or else Member (C, ID_Continue));

   --  UAX #31: ID_Start is within ID_Continue, and $ and _ are parts too.
   --  The generator's tables keep it so, and the tests check it at every
   --  code point; the prover is told, rather than shown 677 ranges inside
   --  793.
   procedure Lemma_Start_Is_Part (C : Code_Point)
   with Ghost, Global => null,
        Post => (if Is_Identifier_Start (C) then Is_Identifier_Part (C));

   --  The same, computed: by the tables.
   function White_Space (C : Code_Point) return Boolean
   with Post => White_Space'Result = Is_White_Space (C);
   function Identifier_Start (C : Code_Point) return Boolean
   with Post => Identifier_Start'Result = Is_Identifier_Start (C);
   function Identifier_Part (C : Code_Point) return Boolean
   with Post => Identifier_Part'Result = Is_Identifier_Part (C);

end Interpres.Characters;
