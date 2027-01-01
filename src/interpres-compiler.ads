--  The compiler: a parsed script's syntax tree to bytecode.
--
--  First it resolves every name. Each function and block gets a scope;
--  var and function declarations are hoisted to their function, let,
--  const and class stay in their block. A name that a nested function
--  uses is captured: it lives in a context (a heap array of slots), and
--  every other local is a register of its frame. Names found nowhere are
--  globals. Then it emits each function's code, the script's first.
with Interpres.Lexer; use Interpres.Lexer;
with Interpres.AST; use Interpres.AST;
with Interpres.Heap; use Interpres.Heap;
with Interpres.Bytecode; use Interpres.Bytecode;

package Interpres.Compiler with SPARK_Mode is

   type Compile_Status is (Ok, Unsupported, Too_Large, Bad_Literal, Early_Error);

   type Program is record
      Code        : Code_Pool;
      Code_Count  : Natural := 0;
      Funcs       : Function_Table;
      Func_Count  : Natural := 0;
      Consts      : Constant_Pool;
      Const_Count : Natural := 0;
      Cache_Count : Natural := 0;
      Main        : Natural := 0;       --  the script's function
   end record;

   procedure Compile
     (S      : Text;
      T      : Tree;
      Root   : Node_Id;
      H      : in out Store;
      P      : in out Program;
      Status : out Compile_Status;
      At_Pos : out Natural;
      Why    : out String;
      Why_Last : out Natural;
      Module : Boolean := False)
   with Pre => Why'First = 1 and then Why'Length >= 200;

end Interpres.Compiler;
