with Interfaces; use Interfaces;
with Interfaces.C; use Interfaces.C;
with System;

package body Sandbox.Locks is

   Target : constant String := Standard'Target_Name;
   X86_64 : constant Boolean := Target'Length >= 6 and then Target (Target'First .. Target'First + 5) = "x86_64";

   ------------------------------------------------------------------------
   --  The system calls used here
   ------------------------------------------------------------------------

   function Prctl (Option : int; A, B, C, D : unsigned_long) return int
   with Import, Convention => C_Variadic_1, External_Name => "prctl";
   function Syscall_Ptr (Number : long; A : System.Address; B, C : unsigned_long) return long
   with Import, Convention => C_Variadic_1, External_Name => "syscall";
   function Syscall_2 (Number : long; A, B : unsigned_long) return long
   with Import, Convention => C_Variadic_1, External_Name => "syscall";
   function Close (Fd : int) return int with Import, Convention => C, External_Name => "close";

   type Limit is record
      Soft, Hard : Unsigned_64;
   end record with Convention => C;
   function Set_Limit (Resource : int; L : access Limit) return int
   with Import, Convention => C, External_Name => "setrlimit";
   function Get_Limit (Resource : int; L : access Limit) return int
   with Import, Convention => C, External_Name => "getrlimit";

   Limit_CPU     : constant := 0;
   Limit_File    : constant := 1;
   Limit_Stack   : constant := 3;
   Limit_Core    : constant := 4;
   Limit_Files   : constant := 7;
   Limit_Address : constant := 9;

   procedure Cap (Resource : int; To : Unsigned_64; Ok : in out Boolean) is
      L : aliased Limit := (To, To);
   begin
      Ok := Set_Limit (Resource, L'Access) = 0 and then Ok;
   end Cap;

   Set_Parent_Death  : constant := 1;
   Set_Dumpable      : constant := 4;
   No_New_Privileges : constant := 38;
   Kill_Signal       : constant := 9;

   procedure Settle (CPU_Seconds, Memory : Long_Long_Integer; Ok : out Boolean) is
   begin
      Ok := Prctl (No_New_Privileges, 1, 0, 0, 0) = 0;
      Ok := Prctl (Set_Dumpable, 0, 0, 0, 0) = 0 and then Ok;
      Ok := Prctl (Set_Parent_Death, Kill_Signal, 0, 0, 0) = 0 and then Ok;
      Cap (Limit_Core, 0, Ok);
      Cap (Limit_File, 0, Ok);
      Cap (Limit_CPU, Unsigned_64 (CPU_Seconds), Ok);
      declare
         L : aliased Limit := (0, 0);
      begin
         Ok := Get_Limit (Limit_Stack, L'Access) = 0 and then Ok;
         Cap (Limit_Stack, Unsigned_64'Min (L.Hard, 64 * 2**20), Ok);
      end;
      Cap (Limit_Address, Unsigned_64 (Memory), Ok);
   end Settle;

   ------------------------------------------------------------------------
   --  Landlock
   ------------------------------------------------------------------------

   Create_Ruleset : constant := 444;
   Restrict_Self  : constant := 446;
   Ask_Version    : constant := 1;

   procedure Deny_Files (Ok : out Boolean) is
      --  What the rules are about; there is no rule, so all of it is denied.
      type Ruleset is record
         Files, Ports, Scopes : Unsigned_64 := 0;
      end record with Convention => C;
      R       : aliased Ruleset;
      Version : constant long := Syscall_Ptr (Create_Ruleset, System.Null_Address, 0, Ask_Version);
      Size    : unsigned_long := 8;
      Fd      : long;
   begin
      Ok := False;
      if Version < 1 then
         return;
      end if;
      --  Read, write, run, list, make and remove; then, as versions add
      --  them: link, truncate and device control.
      R.Files := (case Version is
                     when 1 => 2 ** 13 - 1,
                     when 2 => 2 ** 14 - 1,
                     when 3 | 4 => 2 ** 15 - 1,
                     when others => 2 ** 16 - 1);
      if Version >= 4 then
         R.Ports := 3;               --  listen and connect
         Size := 16;
      end if;
      if Version >= 6 then
         R.Scopes := 3;              --  abstract sockets and signals outside
         Size := 24;
      end if;
      Fd := Syscall_Ptr (Create_Ruleset, R'Address, Size, 0);
      if Fd < 0 then
         return;
      end if;
      Ok := Syscall_2 (Restrict_Self, unsigned_long (Fd), 0) = 0;
      Ok := Close (int (Fd)) = 0 and then Ok;
      Cap (Limit_Files, 0, Ok);      --  (the descriptors open now stay)
   end Deny_Files;

   ------------------------------------------------------------------------
   --  Seccomp: a program for the kernel's packet filter machine, run on
   --  each system call's number and arguments.
   ------------------------------------------------------------------------

   type Instruction is record
      Code     : Unsigned_16;
      If_True  : Unsigned_8;        --  how many instructions to skip
      If_False : Unsigned_8;
      K        : Unsigned_32;
   end record with Convention => C;
   type Code_Array is array (Positive range <>) of aliased Instruction with Convention => C;

   type Program is record
      Length : Unsigned_16;
      Code   : System.Address;
   end record with Convention => C;

   Load   : constant := 16#20#;     --  the word at K
   Equal  : constant := 16#15#;
   At_All : constant := 16#45#;     --  any bit of K
   Answer : constant := 16#06#;

   Allow  : constant := 16#7FFF_0000#;
   Kill   : constant := 16#8000_0000#;

   At_Number : constant := 0;
   At_Arch   : constant := 4;
   Arch_X86  : constant := 16#C000_003E#;
   Set_Filter_Mode : constant := 22;
   Filter_Mode     : constant := 2;

   procedure Deny_Calls (Ok : out Boolean) is
      Code : Code_Array (1 .. 200);
      N    : Natural := 0;

      procedure Put (Op : Unsigned_16; K : Unsigned_32; If_True, If_False : Unsigned_8 := 0) is
      begin
         N := N + 1;
         Code (N) := (Op, If_True, If_False, K);
      end Put;

      --  Argument A's low or high half (little-endian).
      function Low (A : Natural) return Unsigned_32 is (Unsigned_32 (16 + 8 * A));
      function High (A : Natural) return Unsigned_32 is (Low (A) + 4);

      --  Each Permit ends with the answer for its call, so the number is
      --  still loaded where the next one starts.
      procedure Permit (Number : Unsigned_32) is
      begin
         Put (Equal, Number, 0, 1);
         Put (Answer, Allow);
      end Permit;

      --  ... with argument A equal to V, or to V2.
      procedure Permit_Where (Number : Unsigned_32; A : Natural; V, V2 : Unsigned_32) is
      begin
         Put (Equal, Number, 0, 7);
         Put (Load, High (A));
         Put (Equal, 0, 0, 4);
         Put (Load, Low (A));
         Put (Equal, V, 1, 0);
         Put (Equal, V2, 0, 1);
         Put (Answer, Allow);
         Put (Answer, Kill);
      end Permit_Where;

      Executable : constant := 4;
      Anonymous  : constant := 16#20#;
   begin
      Ok := False;
      if not X86_64 then
         return;
      end if;
      Put (Load, At_Arch);
      Put (Equal, Arch_X86, 1, 0);
      Put (Answer, Kill);
      Put (Load, At_Number);
      --  (The x32 calls have numbers of their own, which are not here.)

      Permit_Where (0, 0, 0, 0);        --  read: descriptor 0
      Permit_Where (1, 0, 1, 2);        --  write: 1 or 2

      Put (Equal, 9, 0, 7);             --  mmap: not code, and no file's
      Put (Load, Low (2));
      Put (At_All, Executable, 4, 0);
      Put (Load, Low (3));
      Put (At_All, Anonymous, 0, 2);
      Put (Answer, Allow);
      Put (Answer, Kill);
      Put (Answer, Kill);

      Put (Equal, 10, 0, 4);            --  mprotect: not code
      Put (Load, Low (2));
      Put (At_All, Executable, 1, 0);
      Put (Answer, Allow);
      Put (Answer, Kill);

      Permit_Where (28, 2, 4, 4);       --  madvise: give pages back
      Permit_Where (302, 2, 0, 0);      --  prlimit64: ask, not set

      Permit (11);                      --  munmap
      Permit (12);                      --  brk
      Permit (25);                      --  mremap
      Permit (13);                      --  rt_sigaction
      Permit (14);                      --  rt_sigprocmask
      Permit (15);                      --  rt_sigreturn
      Permit (131);                     --  sigaltstack
      Permit (202);                     --  futex
      Permit (228);                     --  clock_gettime
      Permit (96);                      --  gettimeofday
      Permit (318);                     --  getrandom
      Permit (60);                      --  exit
      Permit (231);                     --  exit_group
      Put (Answer, Kill);

      declare
         P : aliased constant Program := (Unsigned_16 (N), Code'Address);
         function Set_Filter (Option : int; Mode : unsigned_long; Filter : System.Address; D, E : unsigned_long)
           return int
         with Import, Convention => C_Variadic_1, External_Name => "prctl";
      begin
         Ok := Set_Filter (Set_Filter_Mode, Filter_Mode, P'Address, 0, 0) = 0;
      end;
   end Deny_Calls;

end Sandbox.Locks;
