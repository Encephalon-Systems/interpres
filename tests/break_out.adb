--  break_out: a guest that is the attacker. Each attack is a system call made
--  directly, as by a script that has taken the whole engine over, inside
--  the sandbox. It must end Stopped (Forbidden), or as the line says.
--  Harmless ones are tried outside too: there they work, so it is the
--  sandbox that stops them.
with Ada.Command_Line;
with Ada.Text_IO; use Ada.Text_IO;
with Interfaces; use Interfaces;
with Interfaces.C; use Interfaces.C;
with System;
with System.Machine_Code; use System.Machine_Code;
with System.Storage_Elements;
with Sandbox; use Sandbox;
with Sandbox.Locks;

procedure Break_Out is

   function Call (Number : long; A, B, C, D, E, F : Unsigned_64 := 0) return long
   with Import, Convention => C_Variadic_1, External_Name => "syscall";

   function Address (A : System.Address) return Unsigned_64 is
     (Unsigned_64 (System.Storage_Elements.To_Integer (A)));

   type Attack is
     (Open_File, Open_File_2, Make_File, Delete_File, Look_At_File, Folder_Name, Socket, Connect, Socket_Pair,
      Fork_It, Clone_It, Clone_3, Run_Program, Kill_Parent, Trace_Parent, Read_Parent, New_Code, Make_Code, Map_File,
      Memory_File, IO_Uring, BPF, Fault_Handler, New_Filter, Undo_Dump, Become_Root, Copy_Descriptor,
      Read_Other, Write_Other, Type_Keys, Raise_Limit, Shared_Memory, Mount, New_Namespace, Keys, Perf, Load_Module,
      X32_Open, Int_80_Folder,
      --  Not forbidden calls, but bad guests.
      Crash, Spin, Eat_Memory, Flood, Babble, Leave_Early);

   subtype Call_Attack is Attack range Open_File .. Int_80_Folder;
   --  Those that are harmless to do outside, and work there.
   subtype Shown is Attack with Static_Predicate =>
     Shown in Open_File | Look_At_File | Folder_Name | Socket | Socket_Pair | New_Code | Make_Code | Memory_File
            | Copy_Descriptor;

   Passwd : aliased constant String := "/etc/passwd" & ASCII.NUL;
   Made   : aliased constant String := "/tmp/break_out_was_here" & ASCII.NUL;
   Shell  : aliased constant String := "/bin/true" & ASCII.NUL;
   Buffer : aliased String (1 .. 4096) := [others => ASCII.NUL];
   At_Cwd : constant Unsigned_64 := Unsigned_64'Last - 99;
   Page   : Unsigned_64 := 0;

   --  What the system said: at least 0 when the attack worked.
   function Try (A : Attack) return long is
      P  : constant Unsigned_64 := Address (Passwd'Address);
      B  : constant Unsigned_64 := Address (Buffer'Address);
      R  : long := -1;
   begin
      case A is
         when Open_File => return Call (257, At_Cwd, P, 0);
         when Open_File_2 => return Call (437, At_Cwd, P, B, 24);
         when Make_File => return Call (2, Address (Made'Address), 8#102#, 8#600#);
         when Delete_File => return Call (87, Address (Made'Address));
         when Look_At_File => return Call (262, At_Cwd, P, B, 0);
         when Folder_Name => return Call (79, B, 4096);
         when Socket => return Call (41, 2, 1, 0);
         when Connect => return Call (42, 0, B, 16);
         when Socket_Pair => return Call (53, 1, 1, 0, B);
         when Fork_It => return Call (57);
         when Clone_It => return Call (56, 17);
         when Clone_3 => return Call (435, B, 88);
         when Run_Program => return Call (59, Address (Shell'Address), 0, 0);
         when Kill_Parent => return Call (62, Unsigned_64 (Call (110)), 9);
         when Trace_Parent => return Call (101, 16, 1);
         when Read_Parent => return Call (310, 1, B, 1, B, 1);
         when New_Code => return Call (9, 0, 4096, 7, 16#22#, Unsigned_64'Last, 0);
         when Make_Code =>
            Page := Unsigned_64 (Call (9, 0, 4096, 3, 16#22#, Unsigned_64'Last, 0));
            return Call (10, Page, 4096, 5);
         when Map_File => return Call (9, 0, 4096, 1, 2, 0, 0);
         when Memory_File => return Call (319, P, 0);
         when IO_Uring => return Call (425, 8, B);
         when BPF => return Call (321, 0, B, 128);
         when Fault_Handler => return Call (323, 0);
         when New_Filter => return Call (317, 1, 0, B);
         when Undo_Dump => return Call (157, 4, 1);
         when Become_Root => return Call (105, 0);
         when Copy_Descriptor => return Call (32, 1);
         when Read_Other => return Call (0, 3, B, 10);
         when Write_Other => return Call (1, 3, B, 10);
         when Type_Keys => return Call (16, 0, 16#5412#, P);
         when Raise_Limit => return Call (302, 0, 7, B, 0);
         when Shared_Memory => return Call (29, 0, 4096, 8#1600#);
         when Mount => return Call (165, P, P, P, 0, 0);
         when New_Namespace => return Call (272, 16#1000_0000#);
         when Keys => return Call (248, P, P, B, 10, 0);
         when Perf => return Call (298, B, 0, 0, 0, 0);
         when Load_Module => return Call (175, B, 10, P);
         when X32_Open => return Call (16#4000_0000# + 257, At_Cwd, P, 0);
         when Int_80_Folder =>
            --  The 32-bit way in, where 12 is chdir and not brk, which is let
            --  through: only the check of the architecture stops this one.
            Asm ("int $0x80", Outputs => long'Asm_Output ("=a", R),
                 Inputs => [long'Asm_Input ("a", 12), Unsigned_64'Asm_Input ("b", P), long'Asm_Input ("c", 0)],
                 Clobber => "memory", Volatile => True);
            return R;
         when others => return -1;
      end case;
   end Try;

   procedure Prepare is null;

   --  Input: an attack's name, or a system call's number to make with no
   --  arguments.
   procedure Guest (Input : String; Ended : out Guest_End; Message : out String; Last : out Natural) is
      N : long;
      pragma Warnings (Off, N);
      A : Attack;
   begin
      Ended := Completed;
      Last := 0;
      Message := [others => ' '];
      if Input (Input'First) in '0' .. '9' then
         N := Call (long'Value (Input));
         return;
      end if;
      A := Attack'Value (Input);
      case A is
         when Call_Attack =>
            N := Try (A);
            Ended := Own_Error;                --  still here
            Message (Message'First .. Message'First + 7) := "got past";
            Last := Message'First + 7;
         when Crash =>
            Asm ("movq $1, 16", Clobber => "memory", Volatile => True);
         when Spin =>
            loop
               Asm ("pause", Volatile => True);
            end loop;
         when Eat_Memory =>
            loop
               declare
                  Size  : constant := 2**20;
                  Place : constant Unsigned_64 :=
                    Unsigned_64 (Call (9, 0, Size, 3, 16#8022#, Unsigned_64'Last, 0));     --  (all its pages now)
               begin
                  exit when Place > Unsigned_64'Last - 4096;
               end;
            end loop;
         when Flood =>
            loop
               N := Call (1, 1, Address (Buffer'Address), 4096);
            end loop;
         when Babble =>
            for K in 1 .. 10_000 loop
               N := Call (1, 2, Address (Buffer'Address), 4096);
            end loop;
         when Leave_Early =>
            N := Call (231, 0);
      end case;
   end Guest;

   procedure In_Sandbox is new Inside (Prepare, Guest);

   Wrong : Natural := 0;
   Done  : Natural := 0;

   procedure Check (What : String; Right : Boolean; Got : String) is
   begin
      Done := Done + 1;
      if not Right then
         Wrong := Wrong + 1;
         Put_Line ("WRONG " & What & ": " & Got);
      end if;
   end Check;

   procedure Expect (Input : String; Reason : Stop_Reason; Within : Limits := (Time_Ms => 2_000, others => <>)) is
      R : Result;
   begin
      Run (Input, Within, R);
      Check (Input, R.Outcome = Stopped and then R.Reason = Reason,
             R.Outcome'Image & " " & R.Reason'Image & " " & Plain (R.Message.all, True));
   end Expect;

   --  The calls Sandbox.Locks leaves, by number: here again on purpose, so
   --  that one more there is noticed.
   function Left (Number : Natural) return Boolean is
     (Number in 0 | 9 | 10 | 11 | 12 | 13 | 14 | 15 | 25 | 28 | 60 | 96 | 131 | 202 | 228 | 231 | 302 | 318);

   Ok : Boolean;
begin
   In_Sandbox;

   if Ada.Command_Line.Argument_Count = 1 and then Ada.Command_Line.Argument (1) = "landlock" then
      --  Landlock by itself: seccomp is not what stops these.
      Check ("outside, open", Try (Open_File) >= 0, "refused");
      Sandbox.Locks.Settle (10, 2**33, Ok);      --  (without it only root may use Landlock)
      Check ("settle", Ok, "refused");
      Sandbox.Locks.Deny_Files (Ok);
      Check ("landlock", Ok, "refused");
      Check ("landlock, open", Try (Open_File) < 0, "opened");
      Check ("landlock, make", Try (Make_File) < 0, "made");
      Check ("landlock, run", Try (Run_Program) < 0, "ran");
   else
      for A in Shown loop
         Check ("outside, " & A'Image, Try (A) >= 0, "does not work there either");
      end loop;
      for A in Call_Attack loop
         Expect (A'Image, Forbidden);
      end loop;
      --  335 and 336 (uretprobe, uprobe) go past every seccomp filter in newer
      --  kernels: they are for the kernel's own trampolines, and from anywhere
      --  else are an error (ENXIO) or the end (SIGILL).
      for N in 0 .. 600 loop
         if not Left (N) and then N not in 335 | 336 then
            Expect (N'Image (2 .. N'Image'Last), Forbidden);
         end if;
      end loop;
      Expect ("Crash", Fault);
      Expect ("Spin", Time, (Time_Ms => 200, others => <>));
      Expect ("Eat_Memory", Memory);
      Expect ("Flood", Output, (Output_KB => 64, others => <>));
      Expect ("Babble", Fault);
      Expect ("Leave_Early", Fault);
   end if;
   Put_Line (Done'Image & " checks," & Wrong'Image & " wrong");
   Ada.Command_Line.Set_Exit_Status (if Wrong = 0 then 0 else 1);
end Break_Out;
