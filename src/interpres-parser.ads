--  ECMA-262's syntactic grammar (clauses 13 to 16) for scripts: source
--  text into an AST (Interpres.AST), with automatic semicolon insertion
--  (12.10) and the lexer told, at each token, whether a slash there may
--  begin a regular expression.
--
--  Proved, beyond the absence of run-time errors: the tree it leaves is
--  well formed (every child made before its parent), and nodes made
--  before the call are left as they were. Nesting is bounded (Max_Depth),
--  so hostile input cannot exhaust the stack: it is refused.
with Interpres.AST;   use Interpres.AST;
with Interpres.Lexer; use Interpres.Lexer;

package Interpres.Parser with SPARK_Mode is

   Max_Depth : constant := 1_500;

   type Parse_Status is
     (Ok,
      Unexpected,      --  a token the grammar has no place for there
      Bad_Token,       --  text the lexer refuses
      Bad_Target,      --  an assignment to what cannot be assigned
      Too_Deep,        --  nesting past Max_Depth
      Too_Large);      --  the arena is full

   type Result is record
      Status : Parse_Status := Ok;
      At_Pos : Positive := 1;       --  the byte where it went wrong
   end record;

   --  What the source is: a script (16.1), a module (16.2), or a function's
   --  body (as CreateDynamicFunction parses one, and as CommonJS hosts wrap
   --  a file: return is allowed at its top level).
   type Source_Kind is (Script, Module, Function_Body);

   --  The source S as a Program node, Root.
   procedure Parse (S : Text; T : in out Tree; Root : out Node_Id; R : out Result; Kind : Source_Kind := Script)
   with Pre  => Well_Formed (T) and then T.Count = 0,
        Post => Well_Formed (T) and then Root <= T.Count;

end Interpres.Parser;
