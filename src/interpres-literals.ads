--  The values of literals (ECMA-262 12.9): a string literal's code units.
with Interpres.Lexer; use Interpres.Lexer;
with Interpres.UTF16; use Interpres.UTF16;

package Interpres.Literals with SPARK_Mode is

   type Literal_Status is
     (Ok,
      Bad_Escape,    --  \x or \u without its digits, \u{} past 10FFFF
      Bad_Text);     --  bytes that are not UTF-8

   --  12.9.4.2 SV: the string literal S (First .. Last), its quotes
   --  included, as code units in U (1 .. Count). Legacy is set when it
   --  holds a legacy octal escape (\1, \07 ...) or \8 or \9, which strict
   --  code refuses (the parser asks).
   procedure String_Value
     (S       : Text;
      First   : Positive;
      Last    : Positive;
      U       : out Unit_Array;
      Count   : out Natural;
      Legacy  : out Boolean;
      Result  : out Literal_Status)
   with Pre  => First < Last and then Last <= S'Last and then U'First = 1 and then U'Last >= Last - First,
        Post => Count <= Last - First;

end Interpres.Literals;
