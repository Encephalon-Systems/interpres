--  The engine's memory, built for speed: every kind of thing in an arena
--  of its own, numbered from 1 (0 is none). A full arena sets Full, and the
--  script stops with an error, never an overrun.
--
--  What the script can no longer reach is given back by the VM's collector
--  (interpres-vm-collect.adb): things keep their numbers, and freed numbers
--  are given out again in runs (see Run); the unit pool and the slot pool
--  are packed, so a place in them holds only until the next collection.
--
--  - A value is 16 bytes: its kind and a 64-bit payload (a double's bits,
--    or the number of a string or an object).
--  - A string is a run of UTF-16 code units in the unit pool. Strings never
--    change, so they share units: a substring is a window, and appending to
--    the newest string extends it in place (s += x in a loop is linear).
--  - An atom is an interned string: property keys and names are atoms, so
--    they compare as numbers.
--  - An object's properties are slots; its shape (hidden class) says which
--    atom is in which slot. Objects built alike share shapes, so a property
--    instruction can cache (shape, slot).
--  - An array's elements are dense, in the slot pool.
--  - A context holds the variables closures capture: a parent and slots.
with Interfaces; use Interfaces;
with Interpres.UTF16; use Interpres.UTF16;

package Interpres.Heap with SPARK_Mode is

   Max_Units    : constant := 2**27;
   Max_Strings  : constant := 2**24;
   Atom_Buckets : constant := 2**20;
   Max_Shapes   : constant := 2**20;
   Shape_Links  : constant := 2**21;   --  buckets of the shape transition table
   Max_Objects  : constant := 2**23;
   Max_Slots    : constant := 2**26;   --  property values, array elements, context slots
   Max_Contexts : constant := 2**23;

   subtype String_Id is Natural range 0 .. Max_Strings;
   subtype Atom is String_Id;
   subtype Shape_Id is Natural range 0 .. Max_Shapes;
   subtype Object_Id is Natural range 0 .. Max_Objects;
   subtype Slot_Index is Natural range 0 .. Max_Slots;
   subtype Context_Id is Natural range 0 .. Max_Contexts;

   ------------------------------------------------------------------------
   --  Values (6.1)
   ------------------------------------------------------------------------

   type Value_Kind is
     (Undefined, Null_Kind, Boolean_Value, Number_Value, String_Value, Object_Value,
      Symbol_Value,   --  P: the symbol's number (the VM's table)
      BigInt_Value,   --  P: the integer's number (the VM's table of them)
      Empty);   --  a hole in an array, a deleted slot, a let before its declaration

   type Value is record
      Kind : Value_Kind := Undefined;
      P    : Unsigned_64 := 0;
   end record;

   Undefined_Value : constant Value := (Undefined, 0);
   Null_Value      : constant Value := (Null_Kind, 0);
   True_Value      : constant Value := (Boolean_Value, 1);
   False_Value     : constant Value := (Boolean_Value, 0);
   Empty_Value     : constant Value := (Empty, 0);

   function Number (N : Unsigned_64) return Value is ((Number_Value, N));
   function Bool (B : Boolean) return Value is ((Boolean_Value, (if B then 1 else 0)));
   function Str (S : String_Id) return Value is ((String_Value, Unsigned_64 (S)));
   function Obj (O : Object_Id) return Value is ((Object_Value, Unsigned_64 (O)));

   function Sid (V : Value) return String_Id is
     (if V.P <= Unsigned_64 (Max_Strings) then String_Id (V.P) else 0);
   function Oid (V : Value) return Object_Id is
     (if V.P <= Unsigned_64 (Max_Objects) then Object_Id (V.P) else 0);

   ------------------------------------------------------------------------
   --  Strings and atoms
   ------------------------------------------------------------------------

   subtype Unit_Pool is Unit_Array (1 .. Max_Units);
   type String_Entry is record
      First    : Positive := 1;
      Length   : Natural := 0;
      Hash     : Unsigned_32 := 0;
      Hashed   : Boolean := False;
      Interned : Boolean := False;   --  it is the atom of its text
      Built    : Boolean := False;   --  Concat made it: it may be appended to again
      Room     : Natural := 0;       --  units kept free after it, for the next append to it
      Permanent : Boolean := False;  --  the program holds it: never freed
      Shapes   : Shape_Id := 0;      --  an atom: the newest shape that adds it as a key (see Find_Key)
   end record;
   type String_Table is array (1 .. Max_Strings) of String_Entry;
   pragma Suppress_Initialization (String_Table);
   type Atom_Table is array (0 .. Atom_Buckets - 1) of String_Id;

   ------------------------------------------------------------------------
   --  Shapes
   ------------------------------------------------------------------------

   --  A shape is its parent's properties and one more: Key, in slot Slot
   --  (numbered from 0), with these attributes. A root shape (Key 0, no
   --  properties) stands for a prototype: every object starts at its
   --  prototype's root, so a shape also says what the prototype is, and
   --  one shape check covers a property found on the prototype.
   type Shape is record
      Parent       : Shape_Id := 0;
      Proto        : Natural := 0;        --  the prototype (an Object_Id) every object of it has
      Key          : Atom := 0;
      Slot         : Natural := 0;
      Count        : Natural := 0;        --  its properties: Slot + 1
      Jump         : Shape_Id := 0;       --  an ancestor further up (see Ancestor)
      Same_Key     : Shape_Id := 0;       --  the shape before it that adds the same key
      Enumerable   : Boolean := True;
      Writable     : Boolean := True;
      Configurable : Boolean := True;
      Accessor     : Boolean := False;    --  the slot holds an accessor pair
   end record;
   type Shape_Table is array (1 .. Max_Shapes) of Shape;
   pragma Suppress_Initialization (Shape_Table);
   type Link_Table is array (0 .. Shape_Links - 1) of Shape_Id;

   --  Answers of Find_Key. A shape never changes once made, so an answer
   --  ("no such key" too) holds for good.
   Lookup_Size : constant := 2**14;
   type Lookup is record
      Base  : Shape_Id := 0;
      Key   : Atom := 0;
      Found : Shape_Id := 0;
   end record;
   type Lookup_Table is array (Unsigned_32 range 0 .. Lookup_Size - 1) of Lookup;

   ------------------------------------------------------------------------
   --  Objects
   ------------------------------------------------------------------------

   type Object_Class is
     (Ordinary,
      Array_Object,       --  dense elements: Elements, Elem_Cap, Length
      Arguments_Object,   --  as an array
      Script_Function,    --  Code, Context, Home, This_Value (an arrow's)
      Native_Function,    --  Native
      Bound_Function,     --  Target, This_Value, Elements (the bound arguments)
      Error_Object,
      Boolean_Object, Number_Object, String_Object,   --  This_Value holds the primitive
      Accessor_Pair,      --  a getter (Target) and a setter (Home)
      Map_Object, Set_Object, Weak_Map_Object, Weak_Set_Object,   --  entries in Elements, a hash in Table
      Symbol_Object,      --  This_Value holds the symbol
      BigInt_Object,      --  This_Value holds the BigInt
      Date_Object,        --  This_Value holds the time (a number)
      RegExp_Object,      --  Code: the compiled pattern
      Promise_Object,     --  Native: its state; Elements: its reactions
      Generator_Object,   --  a suspended frame (see the VM)
      Iterator_Object);   --  Target: what it walks; Native: the next index; Elements, Length: a for-in's keys

   type Object is record
      Class        : Object_Class := Ordinary;
      Proto        : Object_Id := 0;
      Shape        : Shape_Id := 0;         --  its shape (a root while it has no properties)
      Slots        : Slot_Index := 0;       --  its first slot in the pool
      Capacity     : Natural := 0;          --  slots reserved there
      Elements     : Slot_Index := 0;       --  an array's first element
      Elem_Cap     : Natural := 0;
      Length       : Natural := 0;          --  an array's length
      Extensible   : Boolean := True;
      Code         : Natural := 0;          --  a script function's compiled function
      Context      : Context_Id := 0;       --  ... and the context it closes over
      Home         : Object_Id := 0;
      Target       : Object_Id := 0;
      This_Value   : Value;
      Is_Class     : Boolean := False;
      Is_Arrow     : Boolean := False;
      Derived      : Boolean := False;
      Native       : Natural := 0;
      Frozen       : Boolean := False;          --  Object.freeze: nothing may change
      Sealed       : Boolean := False;          --  Object.seal: nothing may be removed
      Table        : Slot_Index := 0;           --  a Map or Set's hash (entry numbers)
      Table_Cap    : Natural := 0;
      Size         : Natural := 0;              --  its live entries
      Index_Props  : Boolean := False;          --  an array with an element that is a property (attributes)
      No_Name      : Boolean := False;          --  a function whose name was deleted
      No_Length    : Boolean := False;          --  ... whose length was
      Walked       : Boolean := False;          --  a Map or Set with an iterator (while collecting)
      Root         : Shape_Id := 0;             --  the root shape of the objects it is the prototype of (0: none)
   end record;
   type Object_Table is array (1 .. Max_Objects) of Object;
   pragma Suppress_Initialization (Object_Table);

   type Slot_Pool is array (1 .. Max_Slots) of Value;
   pragma Suppress_Initialization (Slot_Pool);

   type Context is record
      Parent : Context_Id := 0;
      Slots  : Slot_Index := 0;
      Count  : Natural := 0;
   end record;
   type Context_Table is array (1 .. Max_Contexts) of Context;
   pragma Suppress_Initialization (Context_Table);

   ------------------------------------------------------------------------
   --  The heap
   ------------------------------------------------------------------------

   --  The collector's mark for each number: 0 for a free one, and for one
   --  given out since the last collection.
   type Mark_Array is array (Positive range <>) of Unsigned_8;
   pragma Suppress_Initialization (Mark_Array);
   --  Numbers are given out one after another, Last + 1 .. Stop: the free
   --  ones between two in use, or the whole table at first.
   type Run is record
      Last : Natural := 0;
      Stop : Natural := 0;
   end record;
   --  A number that was given out and not freed.
   function In_Use (R : Run; Marks : Mark_Array; N : Natural) return Boolean is
     (N in Marks'Range and then (N <= R.Last or else Marks (N) /= 0));

   --  One bit for each unit or slot, by words of 64, and how many are in
   --  use before each word: where packing moves each one to.
   type Bit_Array is array (Natural range <>) of Unsigned_64;
   pragma Suppress_Initialization (Bit_Array);
   type Base_Array is array (Natural range <>) of Natural;
   pragma Suppress_Initialization (Base_Array);

   --  Slots kept back from the limit, for what compiled code takes at once.
   Slot_Margin : constant := 2**16;

   type Store is record
      Units       : Unit_Pool;
      Unit_Count  : Natural range 0 .. Max_Units := 0;
      Strings     : String_Table;
      Str_Count   : String_Id := 0;
      Atoms       : Atom_Table;
      Shapes      : Shape_Table;
      Shape_Count : Shape_Id := 0;
      Links       : Link_Table;
      Lookups     : Lookup_Table;
      --  Counts the changes of shape of objects that are prototypes: what
      --  was found (or not) along a prototype chain holds while it stands.
      Proto_Epoch : Unsigned_64 := 1;
      Objects     : Object_Table;
      Obj_Count   : Object_Id := 0;
      --  Compiled code reads and writes these four, by their distance from Slots.
      Slot_Count  : Slot_Index := 0;
      Slot_Limit  : Natural := Max_Slots - Slot_Margin;    --  a collection is due past it
      Ctx_Run     : Run;
      Slots       : Slot_Pool;
      Contexts    : Context_Table;
      Ctx_Count   : Context_Id := 0;         --  the highest in use at the last collection
      Full        : Boolean := False;

      --  The counts above are the highest numbers ever in use; these say
      --  which are free, and when to collect.
      Obj_Run, Str_Run, Shape_Run : Run;
      Due         : Boolean := False;        --  a collection is wanted (the VM does it between instructions)
      Permanent   : Boolean := False;        --  strings made and interned now are never freed
      Obj_Used, Str_Used, Shape_Used    : Natural := 0;     --  in use, or given out since
      Obj_Limit   : Natural := Max_Objects;
      Str_Limit   : Natural := Max_Strings;
      Shape_Limit : Natural := Max_Shapes;
      Unit_Limit  : Natural := Max_Units;
      Obj_Marks   : Mark_Array (1 .. Max_Objects);
      Str_Marks   : Mark_Array (1 .. Max_Strings);
      Shape_Marks : Mark_Array (1 .. Max_Shapes);
      Ctx_Marks   : Mark_Array (1 .. Max_Contexts);
      Unit_Bits   : Bit_Array (0 .. Max_Units / 64);
      Unit_Base   : Base_Array (0 .. Max_Units / 64);
      Slot_Bits   : Bit_Array (0 .. Max_Slots / 64);
      Slot_Base   : Base_Array (0 .. Max_Slots / 64);
      Work        : Base_Array (1 .. Max_Objects + Max_Contexts);   --  found, and not looked through yet
   end record;

   --  Empty the heap (the arenas' contents are not cleared: counts only).
   --  Zeroed: H is fresh memory, all zero (the tables need no clearing then).
   procedure Reset (H : in out Store; Zeroed : Boolean := False);

   function Length (H : Store; S : String_Id) return Natural is
     (if S in 1 .. H.Str_Count then H.Strings (S).Length else 0);

   function Unit (H : Store; S : String_Id; K : Positive) return Code_Unit is
     (if S in 1 .. H.Str_Count and then K <= H.Strings (S).Length
        and then H.Strings (S).First <= Max_Units - K + 1
      then H.Units (H.Strings (S).First + K - 1) else 0);

   procedure Make_String (H : in out Store; U : Unit_Array; S : out String_Id);
   --  A string of UTF-8 text.
   procedure Make_String (H : in out Store; T : String; S : out String_Id);
   --  A and then B. Appending again and again to the result is linear: a
   --  string made by Concat is copied to twice its room when it is appended
   --  to, and the next append fills that room in place.
   procedure Concat (H : in out Store; A, B : String_Id; S : out String_Id);
   --  The units From .. To of A (1-based; To < From is empty).
   procedure Substring (H : in out Store; A : String_Id; From, To : Natural; S : out String_Id);

   function Same_String (H : Store; A, B : String_Id) return Boolean;
   function Equals_Text (H : Store; A : String_Id; T : String) return Boolean;
   function Less_String (H : Store; A, B : String_Id) return Boolean;
   function To_UTF8 (H : Store; S : String_Id) return String;

   --  Take a dead atom or shape out of its table.
   procedure Forget_Atom (H : in out Store; A : Atom);
   procedure Forget_Shape (H : in out Store; S : Shape_Id);

   --  The atom of S's text.
   procedure Intern (H : in out Store; S : String_Id; A : out Atom);
   --  The atom of the UTF-8 text T (ASCII text that has one already makes no string).
   procedure Intern (H : in out Store; T : String; A : out Atom);

   --  The root shape of objects whose prototype is Proto.
   procedure Root (H : in out Store; Proto : Object_Id; S : out Shape_Id);

   --  The shape of Base plus Key (shared: the same Base, Key and
   --  attributes give the same shape).
   procedure Add_Key (H : in out Store; Base : Shape_Id; Key : Atom;
                      Enumerable, Writable, Configurable, Accessor : Boolean; S : out Shape_Id);
   --  The shape in Base's chain that adds Key (0 when none).
   procedure Find_Key (H : in out Store; Base : Shape_Id; Key : Atom; Found : out Shape_Id);

   procedure New_Object (H : in out Store; Class : Object_Class; Proto : Object_Id; O : out Object_Id);
   --  Give O another prototype (its properties keep their order).
   procedure Set_Proto (H : in out Store; O : Object_Id; Proto : Object_Id);

   --  O's own property Key: its slot in the pool (0 when it has none) and
   --  the shape entry that gives its attributes. One deleted is not there,
   --  though O's shape may still have the key (its slot is then Empty).
   procedure Find_Own (H : in out Store; O : Object_Id; Key : Atom; Slot : out Slot_Index;
                       Entry_Shape : out Shape_Id);
   --  Add O's own property Key with V (the caller knows it has none).
   procedure Add_Own (H : in out Store; O : Object_Id; Key : Atom; V : Value;
                      Enumerable : Boolean := True; Writable : Boolean := True; Configurable : Boolean := True;
                      Accessor : Boolean := False);
   --  Take away O's own property Key: added again it is a new property, the
   --  last in order and with its own attributes.
   procedure Delete_Own (H : in out Store; O : Object_Id; Key : Atom);
   --  Add the property that S adds to O's present shape (S's parent), with V.
   procedure Add_Shaped (H : in out Store; O : Object_Id; S : Shape_Id; V : Value);
   --  Add or replace O's own data property Key.
   procedure Put_Own (H : in out Store; O : Object_Id; Key : Atom; V : Value;
                      Enumerable : Boolean := True; Writable : Boolean := True; Configurable : Boolean := True);

   --  Change the attributes of O's own property Key (its shape is rebuilt).
   procedure Set_Attributes (H : in out Store; O : Object_Id; Key : Atom;
                             Enumerable, Writable, Configurable, Accessor : Boolean);

   --  O's own properties reordered by their keys' code units (a module
   --  namespace's order, 10.4.6.11); each keeps its value and attributes.
   procedure Sort_Keys (H : in out Store; O : Object_Id);

   --  Every own property of O made non-configurable, and (Freeze) every
   --  data property read-only.
   procedure Lock (H : in out Store; O : Object_Id; Freeze : Boolean);

   --  N fresh slots (0 when the pool is full).
   procedure Reserve_Slots (H : in out Store; N : Natural; First : out Slot_Index);

   --  An array's element K (0-based): Empty past its length or in a hole.
   function Element (H : Store; O : Object_Id; K : Natural) return Value;
   procedure Set_Element (H : in out Store; O : Object_Id; K : Natural; V : Value);
   procedure Set_Length (H : in out Store; O : Object_Id; L : Natural);

   --  A context of Count slots, each undefined.
   procedure New_Context (H : in out Store; Parent : Context_Id; Count : Natural; C : out Context_Id);

   --  S's hash, computed once.
   procedure Hash_String (H : in out Store; S : String_Id; V : out Unsigned_32);

end Interpres.Heap;
