--  The virtual machine: runs a compiled script.
--
--  One value stack holds every frame's registers and operands; a frame
--  records where its registers start, its this, its context and where
--  to return. Property instructions keep an inline cache of the last
--  shape they saw. Exceptions unwind to the innermost handler, across
--  frames. Natives (the built-ins) may call back into script code.
with Interpres.Lexer; use Interpres.Lexer;

package Interpres.VM with SPARK_Mode => Off is

   type Run_Status is
     (Completed, Uncaught, Syntax_Error, Unsupported, Out_Of_Memory, Too_Deep,
      Internal_Error);   --  a check in the engine failed: stopped there, a bug to report

   --  Parse, compile and run the script S; console.log writes to standard
   --  output. Message says what stopped it, when it did not complete.
   procedure Run (S : Text; Status : out Run_Status; Message : out String; Last : out Natural)
   with Pre => Message'First = 1 and then Message'Length >= 400;

   --  Load, link and run the module at Path (with the modules it imports,
   --  each once); node:x and bare specifiers are read from Lib.
   procedure Run_Module (Path : String; Lib : String; Status : out Run_Status; Message : out String;
                         Last : out Natural)
   with Pre => Message'First = 1 and then Message'Length >= 400;

   --  From now on, in this process: no file is read (import () finds no
   --  module), the script is not told the folder or the time zone it runs in
   --  (it is UTC), the environment's INTERPRES_ settings count for nothing
   --  and the JIT stays off. For a script nobody trusts (tests/run_sandboxed.adb).
   procedure Isolate;

   --  For test262: run the script Prelude (its harness), then, in the same
   --  engine, the file at Path: a module, or a script (Strict: as if it
   --  began with "use strict").
   procedure Run_Test (Prelude : Text; Path : String; Module, Strict : Boolean; Status : out Run_Status;
                       Message : out String; Last : out Natural)
   with Pre => Message'First = 1 and then Message'Length >= 400;

end Interpres.VM;
