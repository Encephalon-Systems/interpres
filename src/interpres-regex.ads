--  Regular expressions (22.2): a pattern parsed, compiled to a small
--  backtracking program, and run over UTF-16 code units.
--
--  The program is a list of instructions; a split pushes the branch it
--  did not take, and a capture's old value is pushed before it changes,
--  so failing pops back to the last choice with the captures as they
--  were. A loop whose body matched nothing stops (progress is checked),
--  and a lookaround runs as its own anchored match.
with Interpres.UTF16; use Interpres.UTF16;

package Interpres.Regex with SPARK_Mode => Off is

   type Flag_Set is record
      Global, Ignore_Case, Multiline, Dot_All, Unicode, Sticky, Has_Indices, Unicode_Sets : Boolean := False;
   end record;

   --  Flags from their letters; Ok is False for an unknown or repeated one.
   procedure Parse_Flags (S : Unit_Array; F : out Flag_Set; Ok : out Boolean);

   type Pattern (<>) is private;
   type Pattern_Access is access Pattern;

   --  Compile Source; on an error P is null and Message says why.
   procedure Compile (Source : Unit_Array; F : Flag_Set; P : out Pattern_Access; Message : out String;
                      Last : out Natural);

   --  The capture groups (not counting the whole match, group 0).
   function Groups (P : Pattern) return Natural;

   --  Group K's name (empty when it has none).
   function Group_Name (P : Pattern; K : Positive) return Unit_Array;

   function Has_Names (P : Pattern) return Boolean;

   function Flags_Of (P : Pattern) return Flag_Set;

   --  Start and end (0-based, end exclusive) of each group; -1 when unset.
   type Capture_Array is array (Natural range <>) of Integer;

   --  The first match in S at or after From (only at From, Sticky); Caps
   --  has 2 * (Groups + 1) entries. Too_Long: it gave up (the backtracking
   --  ran past its budget).
   procedure Match (P : Pattern; S : Unit_Array; From : Natural; Sticky : Boolean; Caps : out Capture_Array;
                    Found : out Boolean; Too_Long : out Boolean);

private

   type Op_Kind is
     (I_Char,        --  A: the character
      I_Any,         --  any character (the s flag's dot)
      I_Dot,         --  any but a line terminator
      I_Class,       --  A: the class
      I_Split,       --  try A, then B
      I_Jump,        --  A
      I_Save,        --  A: capture slot
      I_Reset,       --  A .. B: capture slots to unset (a new loop iteration)
      I_Bol, I_Eol, I_Word_B, I_Not_Word_B,
      I_Look,        --  A: kind (0 ahead, 1 not ahead, 2 behind, 3 not behind), B: where it continues
      I_Back,        --  A: group
      I_Mark,        --  A: progress register: the position now
      I_Progress,    --  A: progress register: fail unless the position moved
      I_Match);

   type Instruction is record
      Kind : Op_Kind := I_Match;
      A, B : Integer := 0;
   end record;
   type Code_Array is array (Positive range <>) of Instruction;

   type Char_Range is record
      Lo, Hi : Natural := 0;
   end record;
   type Range_Array is array (Positive range <>) of Char_Range;

   type Class_Rec is record
      First, Last : Natural := 0;    --  its ranges
      Negated     : Boolean := False;
   end record;
   type Class_Array is array (Positive range <>) of Class_Rec;

   type Name_Rec is record
      First, Last : Natural := 0;    --  in Names_Text
   end record;
   type Name_Array is array (Positive range <>) of Name_Rec;

   type Pattern (Code_Len, Range_Len, Class_Len, Group_Len, Names_Len, Regs : Natural) is record
      Flags      : Flag_Set;
      Code       : Code_Array (1 .. Code_Len);
      Ranges     : Range_Array (1 .. Range_Len);
      Classes    : Class_Array (1 .. Class_Len);
      Names      : Name_Array (1 .. Group_Len);
      Names_Text : Unit_Array (1 .. Names_Len);
   end record;

end Interpres.Regex;
