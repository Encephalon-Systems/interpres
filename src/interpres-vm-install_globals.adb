with GNAT.OS_Lib;
with Ada.Numerics;

separate (Interpres.VM)
procedure Install_Globals is

   function Fn (Name : String; Id : Native_Id; Len : Natural) return Object_Id is
      F : Object_Id;
   begin
      New_Object (H.all, Native_Function, Function_Proto, F);
      H.Objects (F).Native := Native_Id'Pos (Id);
      H.Objects (F).Code := Atom_Of (Name);
      H.Objects (F).Length := Len;
      return F;
   end Fn;

   procedure Def (O : Object_Id; Name : String; Id : Native_Id; Len : Natural) is
   begin
      Put (O, Atom_Of (Name), Obj (Fn (Name, Id, Len)), Enumerable => False);
   end Def;

   procedure Val (O : Object_Id; Name : String; V : Value) is
   begin
      Add_Own (H.all, O, Atom_Of (Name), V, Enumerable => False, Writable => False, Configurable => False);
   end Val;

   function Make (Proto : Object_Id) return Object_Id is
      O : Object_Id;
   begin
      New_Object (H.all, Ordinary, Proto, O);
      return O;
   end Make;

   --  A constructor on the global object, with its prototype object.
   function Ctor (Name : String; Id : Native_Id; Len : Natural; Proto : Object_Id) return Object_Id is
      F : constant Object_Id := Fn (Name, Id, Len);
   begin
      Add_Own (H.all, F, A_Prototype, Obj (Proto), Enumerable => False, Writable => False, Configurable => False);
      Put (Proto, A_Constructor, Obj (F), Enumerable => False);
      Put (Global, Atom_Of (Name), Obj (F), Enumerable => False);
      return F;
   end Ctor;

   function Num_Val (X : Long_Float) return Value is (Num (X));

   --  A getter (and no setter) called Name on O.
   procedure Getter (O : Object_Id; Name : String; Id : Native_Id) is
      Pair : Object_Id;
   begin
      New_Object (H.all, Accessor_Pair, 0, Pair);
      H.Objects (Pair).Target := Fn ("get " & Name, Id, 0);
      Add_Own (H.all, O, Atom_Of (Name), Obj (Pair), Enumerable => False, Accessor => True);
   end Getter;

   --  A well-known symbol, Symbol.Name.
   procedure Well_Known (Sym : Object_Id; Name : String; N : out Natural) is
      V : Value;
      D : String_Id;
   begin
      Make_String (H.all, "Symbol." & Name, D);
      New_Symbol (D, True, V);
      Val (Sym, Name, V);
      N := Natural (V.P);
   end Well_Known;

   procedure Well_Known (Sym : Object_Id; Name : String) is
      Ignored : Natural;
   begin
      Well_Known (Sym, Name, Ignored);
   end Well_Known;

   procedure Tag (O : Object_Id; T : String) is
      S : String_Id;
   begin
      Make_String (H.all, T, S);
      Add_Own (H.all, O, A_To_String_Tag, Str (S), Enumerable => False, Writable => False);
   end Tag;

   procedure Def_Key (O : Object_Id; Key : Atom; Name : String; Id : Native_Id; Len : Natural) is
   begin
      Put (O, Key, Obj (Fn (Name, Id, Len)), Enumerable => False);
   end Def_Key;

   F : Object_Id;
   M : Object_Id;
begin
   A_Length := Atom_Of ("length");
   A_Prototype := Atom_Of ("prototype");
   A_Constructor := Atom_Of ("constructor");
   A_Name := Atom_Of ("name");
   A_Message := Atom_Of ("message");
   A_To_String := Atom_Of ("toString");
   A_Value_Of := Atom_Of ("valueOf");
   A_Empty := Atom_Of ("");
   A_Undefined := Atom_Of ("undefined");
   A_Null := Atom_Of ("null");
   A_True := Atom_Of ("true");
   A_False := Atom_Of ("false");
   A_Object := Atom_Of ("object");
   A_Function := Atom_Of ("function");
   A_Number := Atom_Of ("number");
   A_String := Atom_Of ("string");
   A_Boolean := Atom_Of ("boolean");
   A_Symbol := Atom_Of ("symbol");
   A_Next := Atom_Of ("next");
   A_Done := Atom_Of ("done");
   A_Value := Atom_Of ("value");
   A_Return := Atom_Of ("return");

   --  The prototypes, before anything that has them.
   New_Object (H.all, Ordinary, 0, Object_Proto);
   New_Object (H.all, Native_Function, Object_Proto, Function_Proto);
   H.Objects (Function_Proto).Code := A_Empty;
   New_Object (H.all, Array_Object, Object_Proto, Array_Proto);
   New_Object (H.all, String_Object, Object_Proto, String_Proto);
   H.Objects (String_Proto).This_Value := Str (A_Empty);
   New_Object (H.all, Number_Object, Object_Proto, Number_Proto);
   H.Objects (Number_Proto).This_Value := Num (0.0);
   New_Object (H.all, Boolean_Object, Object_Proto, Boolean_Proto);
   H.Objects (Boolean_Proto).This_Value := False_Value;
   Error_Proto := Make (Object_Proto);
   Type_Error_Proto := Make (Error_Proto);
   Range_Error_Proto := Make (Error_Proto);
   Reference_Error_Proto := Make (Error_Proto);
   Syntax_Error_Proto := Make (Error_Proto);
   Eval_Error_Proto := Make (Error_Proto);
   URI_Error_Proto := Make (Error_Proto);
   Aggregate_Error_Proto := Make (Error_Proto);
   Iterator_Proto := Make (Object_Proto);
   Map_Iterator_Proto := Make (Iterator_Proto);
   Set_Iterator_Proto := Make (Iterator_Proto);
   Symbol_Proto := Make (Object_Proto);
   Map_Proto := Make (Object_Proto);
   Set_Proto_Obj := Make (Object_Proto);
   Weak_Map_Proto := Make (Object_Proto);
   Weak_Set_Proto := Make (Object_Proto);
   Global := Make (Object_Proto);

   --  Symbol, first: its well-known symbols are keys below.
   F := Ctor ("Symbol", N_Symbol, 0, Symbol_Proto);
   Well_Known (F, "iterator", Sym_Iterator);
   Well_Known (F, "asyncIterator");
   Well_Known (F, "hasInstance");
   Well_Known (F, "toPrimitive", Sym_To_Primitive);
   Well_Known (F, "toStringTag", Sym_To_String_Tag);
   Well_Known (F, "species");
   Well_Known (F, "match", Sym_Match);
   Well_Known (F, "matchAll", Sym_Match_All);
   Well_Known (F, "replace", Sym_Replace);
   Well_Known (F, "search", Sym_Search);
   Well_Known (F, "split", Sym_Split);
   Well_Known (F, "isConcatSpreadable");
   Well_Known (F, "unscopables");
   A_Iterator := Symbols (Sym_Iterator).Key;
   A_To_Primitive := Symbols (Sym_To_Primitive).Key;
   A_To_String_Tag := Symbols (Sym_To_String_Tag).Key;
   Def (F, "for", N_Symbol_For, 1);
   Def (F, "keyFor", N_Symbol_Key_For, 1);
   Def (Symbol_Proto, "toString", N_Symbol_To_String, 0);
   Def (Symbol_Proto, "valueOf", N_Symbol_Value_Of, 0);
   Getter (Symbol_Proto, "description", N_Symbol_Description);
   Def_Key (Iterator_Proto, A_Iterator, "[Symbol.iterator]", N_Iterator_Self, 0);

   --  Generators, Promise, timers
   A_Then := Atom_Of ("then");
   Generator_Proto := Make (Iterator_Proto);
   Def (Generator_Proto, "next", N_Gen_Next, 1);
   Def (Generator_Proto, "return", N_Gen_Return, 1);
   Def (Generator_Proto, "throw", N_Gen_Throw, 1);
   Tag (Generator_Proto, "Generator");
   Promise_Proto := Make (Object_Proto);
   F := Ctor ("Promise", N_Promise, 1, Promise_Proto);
   Def (F, "resolve", N_Promise_Resolve_S, 1);
   Def (F, "reject", N_Promise_Reject_S, 1);
   Def (F, "all", N_Promise_All, 1);
   Def (F, "allSettled", N_Promise_All_Settled, 1);
   Def (F, "race", N_Promise_Race, 1);
   Def (F, "any", N_Promise_Any, 1);
   Def (F, "withResolvers", N_Promise_With_Resolvers, 0);
   Def (Promise_Proto, "then", N_Promise_Then, 2);
   Def (Promise_Proto, "catch", N_Promise_Catch, 1);
   Def (Promise_Proto, "finally", N_Promise_Finally, 1);
   Tag (Promise_Proto, "Promise");
   Timeout_Proto := Make (Object_Proto);
   Def (Timeout_Proto, "unref", N_Timer_Unref, 0);
   Def (Timeout_Proto, "ref", N_Timer_Ref, 0);
   Def (Timeout_Proto, "hasRef", N_Timer_Has_Ref, 0);
   Def (Global, "setTimeout", N_Set_Timeout, 2);
   Def (Global, "setInterval", N_Set_Interval, 2);
   Def (Global, "setImmediate", N_Set_Immediate, 1);
   Def (Global, "clearTimeout", N_Clear_Timer, 1);
   Def (Global, "clearInterval", N_Clear_Timer, 1);
   Def (Global, "clearImmediate", N_Clear_Timer, 1);
   Def (Global, "queueMicrotask", N_Queue_Microtask, 1);

   --  Date
   Date_Proto := Make (Object_Proto);
   F := Ctor ("Date", N_Date, 7, Date_Proto);
   Def (F, "UTC", N_Date_UTC, 7);
   Def (F, "parse", N_Date_Parse, 1);
   Def (F, "now", N_Date_Now, 0);
   Def (Date_Proto, "getTime", N_Date_Get_Time, 0);
   Def (Date_Proto, "valueOf", N_Date_Value_Of, 0);
   Def (Date_Proto, "getTimezoneOffset", N_Date_TZ_Offset, 0);
   Def (Date_Proto, "setTime", N_Date_Set_Time, 1);
   Def (Date_Proto, "toISOString", N_Date_To_ISO, 0);
   Def (Date_Proto, "toJSON", N_Date_To_JSON, 1);
   Def (Date_Proto, "toString", N_Date_To_String, 0);
   Def (Date_Proto, "toDateString", N_Date_To_Date_String, 0);
   Def (Date_Proto, "toTimeString", N_Date_To_Time_String, 0);
   Def (Date_Proto, "toUTCString", N_Date_To_UTC_String, 0);
   Def (Date_Proto, "toLocaleString", N_Date_To_Locale_String, 0);
   Def (Date_Proto, "toLocaleDateString", N_Date_To_Locale_Date_String, 0);
   Def (Date_Proto, "toLocaleTimeString", N_Date_To_Locale_Time_String, 0);
   Def (Date_Proto, "getYear", N_Date_Get_Year, 0);
   Def (Date_Proto, "toGMTString", N_Date_To_UTC_String, 0);
   Def (Date_Proto, "getFullYear", N_Date_Get_Full_Year, 0);
   Def (Date_Proto, "getUTCFullYear", N_Date_Get_UTC_Full_Year, 0);
   Def (Date_Proto, "getMonth", N_Date_Get_Month, 0);
   Def (Date_Proto, "getUTCMonth", N_Date_Get_UTC_Month, 0);
   Def (Date_Proto, "getDate", N_Date_Get_Date, 0);
   Def (Date_Proto, "getUTCDate", N_Date_Get_UTC_Date, 0);
   Def (Date_Proto, "getDay", N_Date_Get_Day, 0);
   Def (Date_Proto, "getUTCDay", N_Date_Get_UTC_Day, 0);
   Def (Date_Proto, "getHours", N_Date_Get_Hours, 0);
   Def (Date_Proto, "getUTCHours", N_Date_Get_UTC_Hours, 0);
   Def (Date_Proto, "getMinutes", N_Date_Get_Minutes, 0);
   Def (Date_Proto, "getUTCMinutes", N_Date_Get_UTC_Minutes, 0);
   Def (Date_Proto, "getSeconds", N_Date_Get_Seconds, 0);
   Def (Date_Proto, "getUTCSeconds", N_Date_Get_UTC_Seconds, 0);
   Def (Date_Proto, "getMilliseconds", N_Date_Get_Milliseconds, 0);
   Def (Date_Proto, "getUTCMilliseconds", N_Date_Get_UTC_Milliseconds, 0);
   Def (Date_Proto, "setFullYear", N_Date_Set_Full_Year, 3);
   Def (Date_Proto, "setUTCFullYear", N_Date_Set_UTC_Full_Year, 3);
   Def (Date_Proto, "setMonth", N_Date_Set_Month, 2);
   Def (Date_Proto, "setUTCMonth", N_Date_Set_UTC_Month, 2);
   Def (Date_Proto, "setDate", N_Date_Set_Date, 1);
   Def (Date_Proto, "setUTCDate", N_Date_Set_UTC_Date, 1);
   Def (Date_Proto, "setHours", N_Date_Set_Hours, 4);
   Def (Date_Proto, "setUTCHours", N_Date_Set_UTC_Hours, 4);
   Def (Date_Proto, "setMinutes", N_Date_Set_Minutes, 3);
   Def (Date_Proto, "setUTCMinutes", N_Date_Set_UTC_Minutes, 3);
   Def (Date_Proto, "setSeconds", N_Date_Set_Seconds, 2);
   Def (Date_Proto, "setUTCSeconds", N_Date_Set_UTC_Seconds, 2);
   Def (Date_Proto, "setMilliseconds", N_Date_Set_Milliseconds, 1);
   Def (Date_Proto, "setUTCMilliseconds", N_Date_Set_UTC_Milliseconds, 1);
   Def_Key (Date_Proto, A_To_Primitive, "[Symbol.toPrimitive]", N_Date_To_Primitive, 1);
   if not Isolated then
      --  For the host's Intl (lib/host): a zone's offset. The host takes it
      --  and removes it from the global object.
      Def (Global, "__interpres_zone_offset", N_Zone_Offset, 2);
      declare
         --  The local zone's name: where /etc/localtime links to, past "zoneinfo/".
         Full : constant String := GNAT.OS_Lib.Normalize_Pathname ("/etc/localtime", Resolve_Links => True);
         Mark : constant String := "/zoneinfo/";
         Name : Natural := 0;
      begin
         for K in Full'First .. Full'Last - Mark'Length + 1 loop
            if Full (K .. K + Mark'Length - 1) = Mark then
               Name := K + Mark'Length;
            end if;
         end loop;
         Put (Global, Atom_Of ("__interpres_local_zone"),
              (if Name = 0 or else Name > Full'Last then New_String ("UTC") else New_String (Full (Name .. Full'Last))),
              Enumerable => False);
      end;

      --  Read-only file access for the host's node:fs, taken and removed by it.
      Def (Global, "__interpres_read_file", N_Read_File, 1);
      Put (Global, Atom_Of ("__interpres_cwd"), New_String (Ada.Directories.Current_Directory), Enumerable => False);
   end if;

   --  RegExp
   A_Last_Index := Atom_Of ("lastIndex");
   RegExp_Proto := Make (Object_Proto);
   F := Ctor ("RegExp", N_RegExp, 2, RegExp_Proto);
   Def (RegExp_Proto, "exec", N_RegExp_Exec, 1);
   Def (RegExp_Proto, "test", N_RegExp_Test, 1);
   Def (RegExp_Proto, "toString", N_RegExp_To_String, 0);
   Def_Key (RegExp_Proto, Symbols (Sym_Match).Key, "[Symbol.match]", N_RegExp_Sym_Match, 1);
   Def_Key (RegExp_Proto, Symbols (Sym_Match_All).Key, "[Symbol.matchAll]", N_RegExp_Sym_Match_All, 1);
   Def_Key (RegExp_Proto, Symbols (Sym_Replace).Key, "[Symbol.replace]", N_RegExp_Sym_Replace, 2);
   Def_Key (RegExp_Proto, Symbols (Sym_Search).Key, "[Symbol.search]", N_RegExp_Sym_Search, 1);
   Def_Key (RegExp_Proto, Symbols (Sym_Split).Key, "[Symbol.split]", N_RegExp_Sym_Split, 2);
   Getter (RegExp_Proto, "source", N_RegExp_Source);
   Getter (RegExp_Proto, "flags", N_RegExp_Flags);
   Getter (RegExp_Proto, "global", N_RegExp_Global);
   Getter (RegExp_Proto, "ignoreCase", N_RegExp_Ignore_Case);
   Getter (RegExp_Proto, "multiline", N_RegExp_Multiline);
   Getter (RegExp_Proto, "dotAll", N_RegExp_Dot_All);
   Getter (RegExp_Proto, "unicode", N_RegExp_Unicode);
   Getter (RegExp_Proto, "sticky", N_RegExp_Sticky);
   Getter (RegExp_Proto, "hasIndices", N_RegExp_Has_Indices);
   Getter (RegExp_Proto, "unicodeSets", N_RegExp_Unicode_Sets);
   Def (String_Proto, "match", N_Str_Match, 1);
   Def (String_Proto, "matchAll", N_Str_Match_All, 1);
   Def (String_Proto, "search", N_Str_Search, 1);

   --  Map, Set, WeakMap, WeakSet
   F := Ctor ("Map", N_Map, 0, Map_Proto);
   Def (Map_Proto, "get", N_Coll_Get, 1);
   Def (Map_Proto, "set", N_Coll_Set, 2);
   Def (Map_Proto, "has", N_Coll_Has, 1);
   Def (Map_Proto, "delete", N_Coll_Delete, 1);
   Def (Map_Proto, "clear", N_Coll_Clear, 0);
   Def (Map_Proto, "forEach", N_Coll_For_Each, 1);
   Def (Map_Proto, "keys", N_Coll_Keys, 0);
   Def (Map_Proto, "values", N_Coll_Values, 0);
   Def (Map_Proto, "entries", N_Coll_Entries, 0);
   Def_Key (Map_Proto, A_Iterator, "entries", N_Coll_Entries, 0);
   Getter (Map_Proto, "size", N_Coll_Size);
   F := Ctor ("Set", N_Set, 0, Set_Proto_Obj);
   Def (Set_Proto_Obj, "add", N_Coll_Add, 1);
   Def (Set_Proto_Obj, "has", N_Coll_Has, 1);
   Def (Set_Proto_Obj, "delete", N_Coll_Delete, 1);
   Def (Set_Proto_Obj, "clear", N_Coll_Clear, 0);
   Def (Set_Proto_Obj, "forEach", N_Coll_For_Each, 1);
   Def (Set_Proto_Obj, "keys", N_Coll_Values, 0);
   Def (Set_Proto_Obj, "values", N_Coll_Values, 0);
   Def (Set_Proto_Obj, "entries", N_Coll_Entries, 0);
   Def_Key (Set_Proto_Obj, A_Iterator, "values", N_Coll_Values, 0);
   Getter (Set_Proto_Obj, "size", N_Coll_Size);
   Tag (Map_Proto, "Map");
   Tag (Set_Proto_Obj, "Set");
   Tag (Weak_Map_Proto, "WeakMap");
   Tag (Weak_Set_Proto, "WeakSet");
   Tag (Symbol_Proto, "Symbol");
   Tag (Map_Iterator_Proto, "Map Iterator");
   Tag (Set_Iterator_Proto, "Set Iterator");
   F := Ctor ("WeakMap", N_Weak_Map, 0, Weak_Map_Proto);
   Def (Weak_Map_Proto, "get", N_Coll_Get, 1);
   Def (Weak_Map_Proto, "set", N_Coll_Set, 2);
   Def (Weak_Map_Proto, "has", N_Coll_Has, 1);
   Def (Weak_Map_Proto, "delete", N_Coll_Delete, 1);
   F := Ctor ("WeakSet", N_Weak_Set, 0, Weak_Set_Proto);
   Def (Weak_Set_Proto, "add", N_Coll_Add, 1);
   Def (Weak_Set_Proto, "has", N_Coll_Has, 1);
   Def (Weak_Set_Proto, "delete", N_Coll_Delete, 1);

   Put (Global, Atom_Of ("globalThis"), Obj (Global), Enumerable => False);
   Val (Global, "undefined", Undefined_Value);
   Val (Global, "NaN", NaN_Value);
   Val (Global, "Infinity", (Number_Value, Interpres.Doubles.Infinity));

   --  console
   M := Make (Object_Proto);
   Def (M, "log", N_Console_Log, 0);
   Def (M, "info", N_Console_Log, 0);
   Def (M, "warn", N_Console_Log, 0);
   Def (M, "error", N_Console_Log, 0);
   Def (M, "debug", N_Console_Log, 0);
   Put (Global, Atom_Of ("console"), Obj (M), Enumerable => False);

   --  Object
   F := Ctor ("Object", N_Object, 1, Object_Proto);
   Def (F, "keys", N_Object_Keys, 1);
   Def (F, "values", N_Object_Values, 1);
   Def (F, "entries", N_Object_Entries, 1);
   Def (F, "assign", N_Object_Assign, 2);
   Def (F, "create", N_Object_Create, 2);
   Def (F, "getPrototypeOf", N_Object_Get_Proto, 1);
   Def (F, "setPrototypeOf", N_Object_Set_Proto, 2);
   Def (F, "defineProperty", N_Object_Define_Property, 3);
   Def (F, "freeze", N_Object_Freeze, 1);
   Def (F, "seal", N_Object_Freeze, 1);
   Def (F, "preventExtensions", N_Object_Freeze, 1);
   Def (F, "isFrozen", N_Object_Is_Frozen, 1);
   Def (F, "getOwnPropertyNames", N_Object_Get_Own_Names, 1);
   Def (F, "getOwnPropertySymbols", N_Object_Get_Own_Symbols, 1);
   Def (F, "hasOwn", N_Object_Has_Own, 2);
   Def (F, "getOwnPropertyDescriptor", N_Object_Get_Own_Descriptor, 2);
   Def (F, "getOwnPropertyDescriptors", N_Object_Get_Own_Descriptors, 1);
   Def (F, "defineProperties", N_Object_Define_Properties, 2);
   Def (F, "seal", N_Object_Seal, 1);
   Def (F, "isSealed", N_Object_Is_Sealed, 1);
   Def (F, "preventExtensions", N_Object_Prevent_Extensions, 1);
   Def (F, "isExtensible", N_Object_Is_Extensible, 1);

   --  Reflect
   M := Make (Object_Proto);
   Def (M, "apply", N_Reflect_Apply, 3);
   Def (M, "construct", N_Reflect_Construct, 2);
   Def (M, "defineProperty", N_Reflect_Define_Property, 3);
   Def (M, "deleteProperty", N_Reflect_Delete_Property, 2);
   Def (M, "get", N_Reflect_Get, 2);
   Def (M, "getOwnPropertyDescriptor", N_Reflect_Get_Own_Descriptor, 2);
   Def (M, "getPrototypeOf", N_Reflect_Get_Proto, 1);
   Def (M, "has", N_Reflect_Has, 2);
   Def (M, "isExtensible", N_Reflect_Is_Extensible, 1);
   Def (M, "ownKeys", N_Reflect_Own_Keys, 1);
   Def (M, "preventExtensions", N_Reflect_Prevent_Extensions, 1);
   Def (M, "set", N_Reflect_Set, 3);
   Def (M, "setPrototypeOf", N_Reflect_Set_Proto, 2);
   Put (Global, Atom_Of ("Reflect"), Obj (M), Enumerable => False);
   Def (F, "fromEntries", N_Object_From_Entries, 1);
   Def (F, "is", N_Object_Is, 2);
   declare
      Pair : Object_Id;
   begin
      New_Object (H.all, Accessor_Pair, 0, Pair);
      H.Objects (Pair).Target := Fn ("get __proto__", N_Proto_Get_Proto, 0);
      H.Objects (Pair).Home := Fn ("set __proto__", N_Proto_Set_Proto, 1);
      Add_Own (H.all, Object_Proto, Atom_Of ("__proto__"), Obj (Pair), Enumerable => False, Accessor => True);
   end;
   Def (Object_Proto, "hasOwnProperty", N_Proto_Has_Own, 1);
   Def (Object_Proto, "toString", N_Proto_To_String, 0);
   Def (Object_Proto, "toLocaleString", N_Proto_To_String, 0);
   Def (Object_Proto, "valueOf", N_Proto_Value_Of, 0);
   Def (Object_Proto, "isPrototypeOf", N_Proto_Is_Prototype_Of, 1);
   Def (Object_Proto, "propertyIsEnumerable", N_Proto_Property_Is_Enumerable, 1);

   --  Function
   F := Ctor ("Function", N_Function, 1, Function_Proto);
   Def (Function_Proto, "call", N_Function_Call, 1);
   Def (Function_Proto, "apply", N_Function_Apply, 2);
   Def (Function_Proto, "bind", N_Function_Bind, 1);
   Def (Function_Proto, "toString", N_Function_To_String, 0);

   --  Array
   F := Ctor ("Array", N_Array, 1, Array_Proto);
   Def (F, "isArray", N_Array_Is_Array, 1);
   Def (F, "from", N_Array_From, 1);
   Def (F, "of", N_Array_Of, 0);
   Def (Array_Proto, "push", N_Array_Push, 1);
   Def (Array_Proto, "pop", N_Array_Pop, 0);
   Def (Array_Proto, "shift", N_Array_Shift, 0);
   Def (Array_Proto, "unshift", N_Array_Unshift, 1);
   Def (Array_Proto, "slice", N_Array_Slice, 2);
   Def (Array_Proto, "splice", N_Array_Splice, 2);
   Def (Array_Proto, "concat", N_Array_Concat, 1);
   Def (Array_Proto, "join", N_Array_Join, 1);
   Def (Array_Proto, "reverse", N_Array_Reverse, 0);
   Def (Array_Proto, "indexOf", N_Array_Index_Of, 1);
   Def (Array_Proto, "lastIndexOf", N_Array_Last_Index_Of, 1);
   Def (Array_Proto, "includes", N_Array_Includes, 1);
   Def (Array_Proto, "map", N_Array_Map, 1);
   Def (Array_Proto, "filter", N_Array_Filter, 1);
   Def (Array_Proto, "forEach", N_Array_For_Each, 1);
   Def (Array_Proto, "reduce", N_Array_Reduce, 1);
   Def (Array_Proto, "reduceRight", N_Array_Reduce_Right, 1);
   Def (Array_Proto, "some", N_Array_Some, 1);
   Def (Array_Proto, "every", N_Array_Every, 1);
   Def (Array_Proto, "find", N_Array_Find, 1);
   Def (Array_Proto, "findIndex", N_Array_Find_Index, 1);
   Def (Array_Proto, "findLast", N_Array_Find_Last, 1);
   Def (Array_Proto, "findLastIndex", N_Array_Find_Last_Index, 1);
   Def (Array_Proto, "sort", N_Array_Sort, 1);
   Def (Array_Proto, "fill", N_Array_Fill, 1);
   Def (Array_Proto, "toString", N_Array_To_String, 0);
   Def (Array_Proto, "flat", N_Array_Flat, 0);
   Def (Array_Proto, "flatMap", N_Array_Flat_Map, 1);
   Def (Array_Proto, "at", N_Array_At, 1);
   Def (Array_Proto, "keys", N_Array_Keys, 0);
   Def (Array_Proto, "values", N_Array_Values, 0);
   Def (Array_Proto, "entries", N_Array_Entries, 0);
   Def (Iterator_Proto, "next", N_Iterator_Next, 0);
   Def_Key (Array_Proto, A_Iterator, "values", N_Array_Values, 0);
   Def (String_Proto, "isWellFormed", N_Str_Is_Well_Formed, 0);
   Def (String_Proto, "toWellFormed", N_Str_To_Well_Formed, 0);
   Def_Key (String_Proto, A_Iterator, "[Symbol.iterator]", N_String_Iterator, 0);

   --  String
   F := Ctor ("String", N_String, 1, String_Proto);
   Def (F, "fromCharCode", N_String_From_Char_Code, 1);
   Def (F, "fromCodePoint", N_String_From_Code_Point, 1);
   Def (String_Proto, "charAt", N_Str_Char_At, 1);
   Def (String_Proto, "charCodeAt", N_Str_Char_Code_At, 1);
   Def (String_Proto, "codePointAt", N_Str_Code_Point_At, 1);
   Def (String_Proto, "indexOf", N_Str_Index_Of, 1);
   Def (String_Proto, "lastIndexOf", N_Str_Last_Index_Of, 1);
   Def (String_Proto, "includes", N_Str_Includes, 1);
   Def (String_Proto, "startsWith", N_Str_Starts_With, 1);
   Def (String_Proto, "endsWith", N_Str_Ends_With, 1);
   Def (String_Proto, "slice", N_Str_Slice, 2);
   Def (String_Proto, "substring", N_Str_Substring, 2);
   Def (String_Proto, "substr", N_Str_Substr, 2);
   Def (String_Proto, "toUpperCase", N_Str_To_Upper, 0);
   Def (String_Proto, "toLowerCase", N_Str_To_Lower, 0);
   Def (String_Proto, "toLocaleUpperCase", N_Str_To_Upper, 0);
   Def (String_Proto, "toLocaleLowerCase", N_Str_To_Lower, 0);
   Def (String_Proto, "trim", N_Str_Trim, 0);
   Def (String_Proto, "trimStart", N_Str_Trim_Start, 0);
   Def (String_Proto, "trimEnd", N_Str_Trim_End, 0);
   Def (String_Proto, "split", N_Str_Split, 2);
   Def (String_Proto, "repeat", N_Str_Repeat, 1);
   Def (String_Proto, "padStart", N_Str_Pad_Start, 2);
   Def (String_Proto, "padEnd", N_Str_Pad_End, 2);
   Def (String_Proto, "concat", N_Str_Concat, 1);
   Def (String_Proto, "toString", N_Str_To_String, 0);
   Def (String_Proto, "valueOf", N_Str_To_String, 0);
   Def (String_Proto, "at", N_Str_At, 1);
   Def (String_Proto, "replace", N_Str_Replace, 2);
   Def (String_Proto, "replaceAll", N_Str_Replace_All, 2);
   Def (String_Proto, "localeCompare", N_Str_Locale_Compare, 1);
   Def (String_Proto, "normalize", N_Str_Normalize, 0);

   --  Number and Boolean
   A_Bigint := Atom_Of ("bigint");
   BigInt_Proto := Make (Object_Proto);
   F := Ctor ("BigInt", N_BigInt, 1, BigInt_Proto);
   Def (F, "asIntN", N_BigInt_As_Int_N, 2);
   Def (F, "asUintN", N_BigInt_As_Uint_N, 2);
   Def (BigInt_Proto, "toString", N_BigInt_To_String, 0);
   Def (BigInt_Proto, "valueOf", N_BigInt_Value_Of, 0);
   Def (BigInt_Proto, "toLocaleString", N_BigInt_To_Locale_String, 0);
   Tag (BigInt_Proto, "BigInt");
   F := Ctor ("Number", N_Number, 1, Number_Proto);
   Def (F, "isInteger", N_Number_Is_Integer, 1);
   Def (F, "isSafeInteger", N_Number_Is_Safe_Integer, 1);
   Def (F, "isFinite", N_Number_Is_Finite, 1);
   Def (F, "isNaN", N_Number_Is_NaN, 1);
   Def (F, "parseFloat", N_Parse_Float, 1);
   Def (F, "parseInt", N_Parse_Int, 2);
   Val (F, "MAX_SAFE_INTEGER", Num_Val (2.0**53 - 1.0));
   Val (F, "MIN_SAFE_INTEGER", Num_Val (-(2.0**53 - 1.0)));
   Val (F, "EPSILON", Num_Val (2.0**(-52)));
   Val (F, "MAX_VALUE", (Number_Value, 16#7FEF_FFFF_FFFF_FFFF#));
   Val (F, "MIN_VALUE", (Number_Value, 1));
   Val (F, "POSITIVE_INFINITY", (Number_Value, Interpres.Doubles.Infinity));
   Val (F, "NEGATIVE_INFINITY", (Number_Value, Interpres.Doubles.Negative_Infinity));
   Val (F, "NaN", NaN_Value);
   Def (Number_Proto, "toString", N_Num_To_String, 1);
   Def (Number_Proto, "toLocaleString", N_Num_To_String, 0);
   Def (Number_Proto, "toFixed", N_Num_To_Fixed, 1);
   Def (Number_Proto, "valueOf", N_Num_Value_Of, 0);
   F := Ctor ("Boolean", N_Boolean, 1, Boolean_Proto);
   Def (Boolean_Proto, "toString", N_Bool_To_String, 0);
   Def (Boolean_Proto, "valueOf", N_Bool_Value_Of, 0);
   Def (Global, "parseInt", N_Parse_Int, 2);
   Def (Global, "parseFloat", N_Parse_Float, 1);
   Def (Global, "isNaN", N_Is_NaN, 1);
   Def (Global, "isFinite", N_Is_Finite, 1);

   --  Math
   M := Make (Object_Proto);
   Put (Global, Atom_Of ("Math"), Obj (M), Enumerable => False);
   Val (M, "PI", Num_Val (Ada.Numerics.Pi));
   Val (M, "E", Num_Val (Ada.Numerics.e));
   Val (M, "LN2", (Number_Value, 16#3FE6_2E42_FEFA_39EF#));
   Val (M, "LN10", (Number_Value, 16#4002_6BB1_BBB5_5516#));
   Val (M, "LOG2E", (Number_Value, 16#3FF7_1547_652B_82FE#));
   Val (M, "LOG10E", (Number_Value, 16#3FDB_CB7B_1526_E50E#));
   Val (M, "SQRT2", (Number_Value, 16#3FF6_A09E_667F_3BCD#));
   Val (M, "SQRT1_2", (Number_Value, 16#3FE6_A09E_667F_3BCD#));
   Def (M, "abs", N_Math_Abs, 1);
   Def (M, "floor", N_Math_Floor, 1);
   Def (M, "ceil", N_Math_Ceil, 1);
   Def (M, "round", N_Math_Round, 1);
   Def (M, "trunc", N_Math_Trunc, 1);
   Def (M, "sign", N_Math_Sign, 1);
   Def (M, "sqrt", N_Math_Sqrt, 1);
   Def (M, "cbrt", N_Math_Cbrt, 1);
   Def (M, "pow", N_Math_Pow, 2);
   Def (M, "min", N_Math_Min, 2);
   Def (M, "max", N_Math_Max, 2);
   Def (M, "sin", N_Math_Sin, 1);
   Def (M, "cos", N_Math_Cos, 1);
   Def (M, "tan", N_Math_Tan, 1);
   Def (M, "asin", N_Math_Asin, 1);
   Def (M, "acos", N_Math_Acos, 1);
   Def (M, "atan", N_Math_Atan, 1);
   Def (M, "atan2", N_Math_Atan2, 2);
   Def (M, "exp", N_Math_Exp, 1);
   Def (M, "expm1", N_Math_Expm1, 1);
   Def (M, "log", N_Math_Log, 1);
   Def (M, "log2", N_Math_Log2, 1);
   Def (M, "log10", N_Math_Log10, 1);
   Def (M, "log1p", N_Math_Log1p, 1);
   Def (M, "random", N_Math_Random, 0);
   Def (M, "hypot", N_Math_Hypot, 2);
   Def (M, "fround", N_Math_Fround, 1);
   Def (M, "imul", N_Math_Imul, 2);
   Def (M, "clz32", N_Math_Clz32, 1);
   Def (M, "sinh", N_Math_Sinh, 1);
   Def (M, "cosh", N_Math_Cosh, 1);
   Def (M, "tanh", N_Math_Tanh, 1);

   --  Errors
   F := Ctor ("Error", N_Error, 1, Error_Proto);
   Put (Error_Proto, A_Name, New_String ("Error"), Enumerable => False);
   Put (Error_Proto, A_Message, Str (A_Empty), Enumerable => False);
   Def (Error_Proto, "toString", N_Error_To_String, 0);
   F := Ctor ("TypeError", N_Type_Error, 1, Type_Error_Proto);
   Put (Type_Error_Proto, A_Name, New_String ("TypeError"), Enumerable => False);
   F := Ctor ("RangeError", N_Range_Error, 1, Range_Error_Proto);
   Put (Range_Error_Proto, A_Name, New_String ("RangeError"), Enumerable => False);
   F := Ctor ("ReferenceError", N_Reference_Error, 1, Reference_Error_Proto);
   Put (Reference_Error_Proto, A_Name, New_String ("ReferenceError"), Enumerable => False);
   F := Ctor ("SyntaxError", N_Syntax_Error, 1, Syntax_Error_Proto);
   Put (Syntax_Error_Proto, A_Name, New_String ("SyntaxError"), Enumerable => False);
   F := Ctor ("EvalError", N_Eval_Error, 1, Eval_Error_Proto);
   Put (Eval_Error_Proto, A_Name, New_String ("EvalError"), Enumerable => False);
   F := Ctor ("URIError", N_URI_Error, 1, URI_Error_Proto);
   Put (URI_Error_Proto, A_Name, New_String ("URIError"), Enumerable => False);
   F := Ctor ("AggregateError", N_Aggregate_Error, 2, Aggregate_Error_Proto);
   Put (Aggregate_Error_Proto, A_Name, New_String ("AggregateError"), Enumerable => False);
   declare
      type Protos is array (1 .. 7) of Object_Id;
      All_Protos : constant Protos :=
        [Type_Error_Proto, Range_Error_Proto, Reference_Error_Proto, Syntax_Error_Proto, Eval_Error_Proto,
         URI_Error_Proto, Aggregate_Error_Proto];
   begin
      for E of All_Protos loop
         Put (E, A_Message, Str (A_Empty), Enumerable => False);
      end loop;
   end;
   Def (Global, "encodeURI", N_Encode_URI, 1);
   Def (Global, "encodeURIComponent", N_Encode_URI_Component, 1);
   Def (Global, "decodeURI", N_Decode_URI, 1);
   Def (Global, "decodeURIComponent", N_Decode_URI_Component, 1);

   --  JSON, Date.now, performance.now
   M := Make (Object_Proto);
   Put (Global, Atom_Of ("JSON"), Obj (M), Enumerable => False);
   Def (M, "stringify", N_JSON_Stringify, 3);
   Def (M, "parse", N_JSON_Parse, 2);
   M := Make (Object_Proto);
   Put (Global, Atom_Of ("performance"), Obj (M), Enumerable => False);
   Def (M, "now", N_Performance_Now, 0);
end Install_Globals;
