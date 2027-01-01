--  The engine's instructions: a stack machine. Each function is compiled
--  to a run of instructions in the code pool; its locals are registers of
--  its frame, and the variables closures capture are slots of contexts.
--
--  Stack effects are written [before] -> [after], the top on the right.
with Interfaces;
with Interpres.Heap; use Interpres.Heap;

package Interpres.Bytecode with SPARK_Mode is

   type Op is
     (Nop,
      Pop,                 --  [v] -> []
      Dup,                 --  [v] -> [v v]
      Dup2,                --  [a b] -> [a b a b]
      Swap,                --  [a b] -> [b a]
      Rot3,                --  [a b c] -> [c a b]   (the top goes under two)
      Rot4,                --  [a b c d] -> [d a b c]
      Push_Undefined, Push_Null, Push_True, Push_False, Push_Empty,
      Push_Number,         --  A: a number constant
      Push_String,         --  A: a string (an atom)

      Load_Local,          --  A: register          [] -> [v]
      Store_Local,         --  A: register          [v] -> [v]
      Put_Local,           --  A: register          [v] -> []   (a store and a pop)
      Check_Local,         --  A: register, B: name; a ReferenceError if it is still Empty (TDZ)
      Load_Ctx,            --  A: contexts up, B: slot
      Store_Ctx,           --  A, B                 [v] -> [v]
      Check_Ctx,           --  A, B, C: name
      Load_Global,         --  A: name, C: cache     [] -> [v]; a ReferenceError if none
      Typeof_Global,       --  A: name, C: cache     [] -> [v]; undefined if none
      Store_Global,        --  A: name, B: 1 in strict code (an undeclared name is an error)
      Declare_Global,      --  A: name, B: 1 for a let/const (not a property of the global object)
      Push_Context,        --  A: slots; a new context under the current one
      Pop_Context,
      Copy_Context,        --  a fresh copy of the current context (a for-let's next iteration)
      Load_This, Load_Callee, Load_New_Target, Load_Arguments,

      New_Object,          --  [] -> [o]
      New_Array,           --  A: n                  [v1 .. vn] -> [a]
      Array_Append,        --  [a v] -> [a]
      Array_Hole,          --  [a] -> [a]
      Array_Spread,        --  [a iterable] -> [a]
      Get_Named,           --  A: key, C: cache      [o] -> [v]
      Get_Named_Keep,      --  A, C                  [o] -> [o v]   (a method call's this)
      Set_Named,           --  A, B: strict, C       [o v] -> [v]
      Get_Keyed,           --                        [o k] -> [v]
      Get_Keyed_Keep,      --                        [o k] -> [o v]
      Set_Keyed,           --  B: strict             [o k v] -> [v]
      Define_Named,        --  A: key, C: cache      [o v] -> [o]   (an object literal's property)
      Define_Keyed,        --                        [o k v] -> [o]
      Define_Getter,       --  A: key, or 0 for [o k f] -> [o]
      Define_Setter,
      Define_Spread,       --                        [o src] -> [o]
      Object_Rest,         --  A: n                  [src k1 .. kn] -> [rest]   (the keys left out)
      Set_Proto_Of,        --                        [o p] -> [o]   (__proto__: p in a literal)
      Delete_Named,        --  A: key, B: strict     [o] -> [b]
      Delete_Keyed,        --  B: strict             [o k] -> [b]
      Op_In,               --                        [k o] -> [b]
      Op_Instanceof,       --                        [v f] -> [b]

      Add, Sub, Mul, Div, Modulo, Exp, Shl, Sar, Shr, Bit_And, Bit_Or, Bit_Xor,
      Eq, Ne, Strict_Eq, Strict_Ne, Lt, Gt, Le, Ge,
      Neg, Plus, Op_Not, Bit_Not, Op_Typeof, To_Numeric, Inc, Dec,
      To_String,           --  [v] -> [s]   (a template's substitution)
      To_Property_Key,

      Jump,                --  A: target
      Jump_If_False,       --  A                     [v] -> []
      Jump_If_True,        --  A                     [v] -> []
      Jump_If_False_Keep,  --  A: && : jumps keeping v when falsy, else pops it
      Jump_If_True_Keep,   --  A: ||
      Jump_If_Not_Nullish_Keep,  --  A: ?? : jumps keeping v when it is not null or undefined, else pops
      Jump_If_Nullish,     --  A: ?. : when v is null or undefined, pops it, pushes undefined and jumps
      Jump_If_Not_Empty,   --  A: a default: jumps when v is not undefined (keeps it), else pops

      Make_Closure,        --  A: function            [] -> [f]
      Make_Class,          --  A: constructor function, B: 1 when it extends  [super?] -> [f proto]
      Yield_Op,            --                         [v] -> [sent]  (suspends the generator)
      Await_Op,            --                         [v] -> [result] (suspends the async function)
      Push_Module,         --  A: the specifier (an atom)          [] -> [namespace]
      Load_Namespace,      --                         [] -> [this module's namespace]
      Export_Binding,      --  A: export name, B: slot, C: depth  [ns] -> [ns]  (a live getter)
      Export_From,         --  A: export name, B: its name there  [ns m] -> [ns m]
      Export_Star,         --                         [ns m] -> [ns]
      Set_Home,            --  C: depth of the home object under the top  [.. home .. f] -> same
      Set_Field_Init,      --                         [f proto init] -> [f proto]
      Call,                --  A: argc                [f this a1 .. an] -> [r]
      Call_Spread,         --                         [f this args] -> [r]
      Construct,           --  A: argc                [f a1 .. an] -> [o]
      Construct_Spread,    --                         [f args] -> [o]
      Super_Call,          --  A: argc                [a1 .. an] -> [this]
      Super_Call_Spread,   --                         [args] -> [this]
      Load_Super_Proto,    --                         [] -> [p]  (the home object's prototype)
      Return_Op,           --                         [v] -> (caller: [v])
      Check_Object,        --  A: message             [v] -> [v]   a TypeError unless an object

      Throw,               --                         [v] -> (unwinds)
      Dynamic_Import,      --  import (spec): pop the specifier, push a promise; B: the importing module
      Import_Meta,         --  import.meta; B: the module
      Push_BigInt,         --  A: the literal's digits (an atom), without its n
      Make_Regexp,         --  A: the pattern's source (an atom), B: its flags (an atom)
      Throw_Error,         --  A: the kind (0 TypeError, 1 ReferenceError, 2 SyntaxError, 3 RangeError), B: message
      Try_Begin,           --  A: the catch target
      Try_End,
      Push_Exception,      --  [] -> [e]  (the caught value, first in a catch)

      For_In_Start,        --                         [o] -> [it]
      For_In_Next,         --  A: the exit            [it] -> [it k]  or [] at the end, jumping
      Iter_Start,          --                         [v] -> [it]
      Iter_Next,           --  A: the exit            [it] -> [it v]  or [] at the end, jumping
      Iter_Close,          --                         [it] -> []
      Iter_Value,          --                         [it] -> [it v]  (v undefined once it is done)
      Iter_Rest,           --                         [it] -> [it a]  (the rest of it, as an array)

      --  Pairs and triples the compiler joins (Interpres.Compiler.Join). The
      --  first instruction's code is replaced; the ones after it stay in
      --  their places, give their operands, and are skipped, so a jump to one
      --  of them still finds it.
      Load_Two_Locals,     --  Load_Local, Load_Local
      Put_Load_Local,      --  Put_Local, Load_Local
      Clear_Local,         --  Push_Empty, Put_Local     A: the register
      Load_Local_Number,   --  Load_Local, Push_Number
      Inc_Local,           --  Load_Local, Inc, Put_Local, of one register
      Load_Checked_Ctx,    --  Load_Ctx, Check_Ctx

      Debugger);

   type Instruction is record
      Code : Op := Nop;
      Has_Native : Boolean := False;     --  the JIT's code can be entered here
      A    : Integer := 0;
      B    : Integer := 0;
      C    : Natural := 0;     --  a cache slot, or a third operand
      Pos  : Natural := 0;     --  the source byte, for errors
   end record;

   Max_Code : constant := 2**22;
   type Code_Pool is array (1 .. Max_Code) of Instruction;
   pragma Suppress_Initialization (Code_Pool);

   Max_Constants : constant := 2**20;
   type Constant_Pool is array (1 .. Max_Constants) of Interfaces.Unsigned_64;
   pragma Suppress_Initialization (Constant_Pool);

   --  A compiled function.
   Max_Functions : constant := 2**16;
   type Function_Info is record
      First       : Positive := 1;        --  its first instruction
      Last        : Natural := 0;
      Params      : Natural := 0;         --  the formal parameters before a rest, or a default
      Registers   : Natural := 0;         --  locals, parameters included
      Ctx_Slots   : Natural := 0;         --  its function scope's context, 0: none
      Name        : Atom := 0;
      Is_Arrow    : Boolean := False;
      Is_Strict   : Boolean := False;
      Is_Method   : Boolean := False;
      Is_Class_Ctor : Boolean := False;
      Is_Derived  : Boolean := False;
      Uses_Arguments : Boolean := False;
      Has_Rest    : Boolean := False;     --  the arguments past Params go to register Params, as an array
      Simple_Params : Boolean := True;    --  no defaults, patterns or rest: arguments fill registers
      Plain_Call  : Boolean := False;     --  a call only fills registers: no arguments object, rest or coroutine
      Length      : Natural := 0;         --  its length property
      Node        : Natural := 0;         --  its syntax node (for toString and errors)
      Is_Generator : Boolean := False;
      Is_Async    : Boolean := False;
      Field_Init  : Natural := 0;         --  a class constructor's instance field initialiser (a function)
   end record;
   type Function_Table is array (1 .. Max_Functions) of Function_Info;
   pragma Suppress_Initialization (Function_Table);

   --  Inline caches: what a property instruction found last, for objects
   --  of one shape. A read finds the slot in the object itself (In_Own),
   --  in an object of its prototype chain (In_Proto: Holder, good while the
   --  heap's Proto_Epoch stands), or behind a module namespace's getter
   --  (In_Binding: Holder is the namespace, Slot is in the slot pool). A
   --  write also keeps the last shape it added its property to
   --  (Add_Shape), the one that made (Next), and the epoch in which no
   --  setter or read-only property stood in the way up the chain.
   Max_Caches : constant := 2**20;
   type Cache_Place is (In_Own, In_Proto, In_Binding, In_String_Proto);
   type Cache is record
      Shape     : Shape_Id := 0;
      Place     : Cache_Place := In_Own;
      Holder    : Object_Id := 0;
      Slot      : Natural := 0;       --  the slot's offset in its object
      Epoch     : Interfaces.Unsigned_64 := 0;
      Add_Shape : Shape_Id := 0;
      Next      : Shape_Id := 0;
   end record;
   type Cache_Table is array (1 .. Max_Caches) of Cache;
   pragma Suppress_Initialization (Cache_Table);

end Interpres.Bytecode;
