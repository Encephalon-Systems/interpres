--  The engine: it runs a script (ECMA-262 16.1.6 ScriptEvaluation) by
--  walking its syntax tree, with the heap of Interpres.Heap and the
--  built-ins of 20 to 23 (Object, Function, Array, String, Number,
--  Boolean, Math, the errors) and console.log.
--
--  Every run ends: each step spends one unit of the budget it is given,
--  and calls nest at most Max_Calls deep. A run that spends its budget,
--  nests too deep or fills the heap stops with a status, never an
--  overrun. A JavaScript exception that no catch takes stops the script
--  as the specification says, and is reported.
with Interpres.Lexer; use Interpres.Lexer;

package Interpres.Engine with SPARK_Mode is

   Max_Calls : constant := 800;

   type Run_Status is
     (Completed,
      Uncaught,        --  an exception reached the top: Message says which
      Syntax_Error,    --  the parser refused the script
      Out_Of_Budget,   --  the steps ran out
      Too_Deep,        --  calls nested past Max_Calls
      Out_Of_Memory,   --  an arena of the heap is full
      Unsupported);    --  a construct this engine does not run yet

   Max_Message : constant := 400;

   type Run_Result is record
      Status  : Run_Status := Completed;
      Message : String (1 .. Max_Message) := [others => ' '];
      Length  : Natural range 0 .. Max_Message := 0;
   end record;

   --  Run the script S. What console.log prints goes to standard output.
   procedure Run (S : Text; Budget : Natural; R : out Run_Result);

end Interpres.Engine;
