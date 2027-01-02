with Ada.Command_Line;
with Ada.Unchecked_Deallocation;
with Interfaces; use Interfaces;
with Interfaces.C; use Interfaces.C;
with Interfaces.C.Strings; use Interfaces.C.Strings;
with System;
with Sandbox.Locks;

package body Sandbox is

   Inner_Name : constant String := "sandbox-inside";

   ------------------------------------------------------------------------
   --  The system calls used here
   ------------------------------------------------------------------------

   type Two is array (0 .. 1) of aliased int with Convention => C;
   type Args_Array is array (Natural range <>) of aliased chars_ptr with Convention => C;
   type Poll_Rec is record
      Fd      : int;
      Events  : short;
      Revents : short := 0;
   end record with Convention => C;
   type Poll_Array is array (1 .. 3) of aliased Poll_Rec with Convention => C;
   type Time_Rec is record
      Seconds, Nanos : long := 0;
   end record with Convention => C;
   --  The start of struct rusage: two times, then the most memory it had.
   type Usage_Rest is array (1 .. 24) of long with Convention => C;
   type Usage is record
      User, System_Time : Time_Rec;
      Max_Kbytes        : long := 0;
      Rest              : Usage_Rest := [others => 0];
   end record with Convention => C;

   function Pipe2 (Fds : access Two; Flags : int) return int with Import, Convention => C, External_Name => "pipe2";
   function Fcntl (Fd, Command : int; Arg : long) return int
   with Import, Convention => C_Variadic_2, External_Name => "fcntl";
   function Fork return int with Import, Convention => C, External_Name => "fork";
   function Dup2 (From, To : int) return int with Import, Convention => C, External_Name => "dup2";
   function Exec (Path : chars_ptr; Argv, Envp : System.Address) return int
   with Import, Convention => C, External_Name => "execve";
   procedure Leave (Code : int) with Import, Convention => C, External_Name => "_exit", No_Return;
   function Kill (Pid, Signal : int) return int with Import, Convention => C, External_Name => "kill";
   function Wait4 (Pid : int; Status : access int; Options : int; U : access Usage) return int
   with Import, Convention => C, External_Name => "wait4";
   function Poll (P : access Poll_Rec; N : unsigned_long; Ms : int) return int
   with Import, Convention => C, External_Name => "poll";
   function C_Read (Fd : int; B : System.Address; N : size_t) return long
   with Import, Convention => C, External_Name => "read";
   function C_Write (Fd : int; B : System.Address; N : size_t) return long
   with Import, Convention => C, External_Name => "write";
   function C_Open (Path : chars_ptr; Flags : int) return int
   with Import, Convention => C_Variadic_2, External_Name => "open";
   function Close (Fd : int) return int with Import, Convention => C, External_Name => "close";
   function Close_Range (Number : long; First, Last, Flags : unsigned_long) return long
   with Import, Convention => C_Variadic_1, External_Name => "syscall";
   function Clock_Gettime (Clock : int; T : access Time_Rec) return int
   with Import, Convention => C, External_Name => "clock_gettime";
   function Signal (Number : int; Handler : System.Address) return System.Address
   with Import, Convention => C, External_Name => "signal";
   function Ignore return System.Address is (System'To_Address (1));

   Sig_Kill  : constant := 9;
   Sig_Pipe  : constant := 13;
   Sig_CPU   : constant := 24;
   Sig_Sys   : constant := 31;
   No_Hang   : constant := 1;
   Can_Read  : constant := 1;
   Can_Write : constant := 4;
   Cloexec   : constant := 8#2000000#;
   Dup_High  : constant := 1030;          --  F_DUPFD_CLOEXEC
   Set_Flags : constant := 4;             --  F_SETFL
   Non_Block : constant := 8#4000#;
   Close_Range_Number : constant := 436;

   function Now_Ms return Long_Long_Integer is
      T : aliased Time_Rec;
   begin
      if Clock_Gettime (1, T'Access) /= 0 then
         return Long_Long_Integer'Last / 2;          --  (past any limit)
      end if;
      return Long_Long_Integer (T.Seconds) * 1000 + Long_Long_Integer (T.Nanos) / 1_000_000;
   end Now_Ms;

   function Image (N : Long_Long_Integer) return String is
      S : constant String := N'Image;
   begin
      return S (S'First + (if N >= 0 then 1 else 0) .. S'Last);
   end Image;

   ------------------------------------------------------------------------
   --  Inside
   ------------------------------------------------------------------------

   --  Says T on descriptor 2, which goes to the process outside.
   procedure Tell (T : String) is
      Done : Natural := 0;
      N    : long;
   begin
      while Done < T'Length loop
         N := C_Write (2, T (T'First + Done)'Address, size_t (T'Length - Done));
         exit when N <= 0;
         Done := Done + Natural (N);
      end loop;
   end Tell;

   Locked : constant String := "LOCKED";

   --  The pages of addresses this process has (0: cannot tell).
   function Own_Pages return Long_Long_Integer is
      Path : chars_ptr := New_String ("/proc/self/statm");
      Fd   : constant int := C_Open (Path, 0);
      B    : String (1 .. 64);
      N    : long := 0;
      V    : Long_Long_Integer := 0;
   begin
      Free (Path);
      if Fd < 0 then
         return 0;
      end if;
      N := C_Read (Fd, B'Address, B'Length);
      if Close (Fd) /= 0 then
         return 0;
      end if;
      for K in 1 .. Integer (N) loop
         exit when B (K) not in '0' .. '9';
         V := V * 10 + Character'Pos (B (K)) - 48;
      end loop;
      return V;
   end Own_Pages;

   --  The buffer of C's stdout, set here so that the C library does not
   --  ask about the descriptor later. Each line goes out as it ends, so what
   --  a stopped guest had printed is not lost.
   Out_Buffer : String (1 .. 65_536);
   By_Line    : constant := 1;
   C_Stdout   : System.Address with Import, Convention => C, External_Name => "stdout";
   function Set_Buffer (File, Buffer : System.Address; Mode : int; Size : size_t) return int
   with Import, Convention => C, External_Name => "setvbuf";
   function Flush (File : System.Address) return int with Import, Convention => C, External_Name => "fflush";

   procedure Inside is
      package Args renames Ada.Command_Line;
   begin
      if Args.Command_Name /= Inner_Name or else Args.Argument_Count /= 3 then
         return;
      end if;
      declare
         Seconds   : constant Long_Long_Integer := Long_Long_Integer'Value (Args.Argument (1));
         Memory    : constant Long_Long_Integer := Long_Long_Integer'Value (Args.Argument (2));
         Need_Land : constant Boolean := Args.Argument (3) = "landlock";
         --  A guest may reserve tables whole and touch what it uses: they are
         --  addresses, not memory.
         Tables    : constant := 4 * 2**30;
         Pages     : constant Long_Long_Integer := Own_Pages;
         Ok        : Boolean;
         Script    : Byte_Text := new String (1 .. 65_536);
         Length    : Natural := 0;
         N         : long;
      begin
         if Set_Buffer (C_Stdout, Out_Buffer'Address, By_Line, Out_Buffer'Length) /= 0 or else Pages = 0 then
            Tell ("cannot start");
            Leave (1);
         end if;
         Prepare;
         Sandbox.Locks.Settle (Seconds, Pages * 4096 + Tables + Memory, Ok);
         if not Ok then
            Tell ("this system refused the limits");
            Leave (1);
         end if;
         Sandbox.Locks.Deny_Files (Ok);
         if not Ok and then Need_Land then
            Tell ("this system has no Landlock (Linux 5.13 or later, turned on)");
            Leave (1);
         end if;
         Sandbox.Locks.Deny_Calls (Ok);
         if not Ok then
            Tell ("this system refused the seccomp filter (x86-64 Linux)");
            Leave (1);
         end if;
         Tell (Locked & ASCII.LF);

         --  From here on nothing can be opened, and the input is read.
         loop
            if Length = Script'Last then
               declare
                  Bigger : constant Byte_Text := new String (1 .. 2 * Script'Last);
                  procedure Free is new Ada.Unchecked_Deallocation (String, Byte_Text);
               begin
                  Bigger (1 .. Length) := Script (1 .. Length);
                  Free (Script);
                  Script := Bigger;
               end;
            end if;
            N := C_Read (0, Script (Length + 1)'Address, size_t (Script'Last - Length));
            exit when N <= 0;
            Length := Length + Natural (N);
         end loop;
         declare
            Ended   : Guest_End;
            Message : String (1 .. 1_000) := [others => ' '];
            Last    : Natural;
         begin
            Guest (Script (1 .. Length), Ended, Message, Last);
            if Flush (C_Stdout) /= 0 then
               Leave (1);
            end if;
            Tell (Guest_End'Image (Ended) & " " & Message (1 .. Last));
            Leave (0);
         end;
      end;
   exception
      when others =>
         Tell ("BROKEN");
         Leave (1);
   end Inside;

   ------------------------------------------------------------------------
   --  Outside
   ------------------------------------------------------------------------

   --  A pipe whose two ends are neither 0, 1 nor 2.
   procedure Make_Pipe (P : out Two; Ok : out Boolean) is
      Raw : aliased Two;
   begin
      Ok := Pipe2 (Raw'Access, Cloexec) = 0;
      if not Ok then
         P := [-1, -1];
         return;
      end if;
      P := Raw;
      for K in P'Range loop
         if Raw (K) < 3 then
            P (K) := Fcntl (Raw (K), Dup_High, 3);
            Ok := P (K) >= 3 and then Close (Raw (K)) = 0 and then Ok;
         end if;
      end loop;
   end Make_Pipe;

   --  The kilobytes of memory process Pid has now; the largest number when
   --  they cannot be told, so that it is stopped.
   function Resident_KB (Pid : int) return Long_Long_Integer is
      Path : chars_ptr := New_String ("/proc/" & Image (Long_Long_Integer (Pid)) & "/statm");
      Fd   : constant int := C_Open (Path, Cloexec);
      B    : String (1 .. 128);
      N    : long := 0;
      K    : Positive := 1;
      V    : Long_Long_Integer := 0;
   begin
      Free (Path);
      if Fd < 0 then
         return Long_Long_Integer'Last;
      end if;
      N := C_Read (Fd, B'Address, B'Length);
      if Close (Fd) /= 0 or else N <= 0 then
         return Long_Long_Integer'Last;
      end if;
      while K <= Integer (N) and then B (K) /= ' ' loop
         K := K + 1;
      end loop;
      K := K + 1;
      while K <= Integer (N) and then B (K) in '0' .. '9' loop
         V := V * 10 + Character'Pos (B (K)) - 48;
         K := K + 1;
      end loop;
      return V * 4;
   end Resident_KB;

   procedure Run (Input : String; Within : Limits; R : out Result; Program : String := "/proc/self/exe") is
      To_It, From_It, Told : Two := [-1, -1];
      Ok, Ok2, Ok3 : Boolean;
      Pid          : int;
      Begun        : constant Long_Long_Integer := Now_Ms;
      Deadline     : constant Long_Long_Integer := Begun + Long_Long_Integer (Within.Time_Ms);
      Memory_Bytes : constant Long_Long_Integer := Long_Long_Integer (Within.Memory_MB) * 2**20;
      Output_Most  : constant Natural := Within.Output_KB * 1024;

      Out_Text   : Byte_Text := new String (1 .. 4096);
      Out_Length : Natural := 0;
      Status     : String (1 .. 1_200);
      Status_Length : Natural := 0;
      Sent       : Natural := 0;
      Reason     : Stop_Reason := None;
      Code       : aliased int := 0;
      Used       : aliased Usage;

      procedure Close_End (Fd : in out int) is
      begin
         if Fd >= 0 and then Close (Fd) /= 0 then
            null;
         end if;
         Fd := -1;
      end Close_End;

      procedure Stop (Why : Stop_Reason) is
      begin
         if Reason = None then
            Reason := Why;
         end if;
         if Kill (Pid, Sig_Kill) /= 0 then
            null;              --  (it has ended already)
         end if;
      end Stop;

      --  What there is to read on the output; False at its end.
      function Take_Output return Boolean is
         B : String (1 .. 65_536);
         N : constant long := C_Read (From_It (0), B'Address, B'Length);
         G : constant Natural := Natural (long'Max (N, 0));
         Keep : constant Natural := Natural'Min (G, Output_Most - Out_Length);
      begin
         if Keep > 0 then
            if Out_Length + Keep > Out_Text'Last then
               declare
                  Bigger : constant Byte_Text :=
                    new String (1 .. Natural'Min (2 * (Out_Length + Keep), Natural'Max (Output_Most, 4096)));
                  procedure Free is new Ada.Unchecked_Deallocation (String, Byte_Text);
               begin
                  Bigger (1 .. Out_Length) := Out_Text (1 .. Out_Length);
                  Free (Out_Text);
                  Out_Text := Bigger;
               end;
            end if;
            Out_Text (Out_Length + 1 .. Out_Length + Keep) := B (1 .. Keep);
            Out_Length := Out_Length + Keep;
         end if;
         if G > Keep then
            Stop (Output);
         end if;
         return N > 0;
      end Take_Output;

      function Take_Status return Boolean is
         B : String (1 .. 1_024);
         N : constant long := C_Read (Told (0), B'Address, B'Length);
      begin
         for K in 1 .. Integer (N) loop
            exit when Status_Length = Status'Last;
            Status_Length := Status_Length + 1;
            Status (Status_Length) := B (K);
         end loop;
         return N > 0;
      end Take_Status;

      procedure Not_Made (Why : String) is
      begin
         R := (Outcome => Not_Run, Message => new String'(Why), Output => new String'(""), others => <>);
      end Not_Made;

      Was_Pipe : System.Address;
   begin
      if Input'Length > Max_Input then
         Not_Made ("the input is over 16 MB");
         return;
      end if;
      Make_Pipe (To_It, Ok);
      Make_Pipe (From_It, Ok2);
      Make_Pipe (Told, Ok3);
      if not (Ok and then Ok2 and then Ok3) then
         for K in Two'Range loop
            Close_End (To_It (K));
            Close_End (From_It (K));
            Close_End (Told (K));
         end loop;
         Not_Made ("cannot make pipes");
         return;
      end if;

      declare
         Seconds : constant Long_Long_Integer := Long_Long_Integer (Within.Time_Ms) / 1000 + 2;
         Path    : chars_ptr := New_String (Program);
         Argv    : Args_Array :=
           [New_String (Inner_Name), New_String (Image (Seconds)), New_String (Image (Memory_Bytes)),
            New_String ((if Within.Without_Landlock then "any" else "landlock")), Null_Ptr];
         Envp    : constant Args_Array := [0 => Null_Ptr];       --  it is told nothing of ours
      begin
         Pid := Fork;
         if Pid = 0 then
            if Dup2 (To_It (0), 0) = 0 and then Dup2 (From_It (1), 1) = 1 and then Dup2 (Told (1), 2) = 2
              and then Close_Range (Close_Range_Number, 3, unsigned_long (Unsigned_32'Last), 0) = 0
            then
               Code := Exec (Path, Argv'Address, Envp'Address);
            end if;
            Leave (1);
         end if;
         Free (Path);
         for A of Argv loop
            Free (A);
         end loop;
      end;
      Close_End (To_It (0));
      Close_End (From_It (1));
      Close_End (Told (1));
      if Pid < 0 then
         Close_End (To_It (1));
         Close_End (From_It (0));
         Close_End (Told (0));
         Not_Made ("cannot start a process");
         return;
      end if;
      Was_Pipe := Signal (Sig_Pipe, Ignore);
      for Fd of Two'[To_It (1), From_It (0)] loop
         if Fcntl (Fd, Set_Flags, Non_Block) /= 0 then
            Stop (Fault);
         end if;
      end loop;
      if Fcntl (Told (0), Set_Flags, Non_Block) /= 0 then
         Stop (Fault);
      end if;
      if Input'Length = 0 then
         Close_End (To_It (1));
      end if;

      loop
         declare
            P    : aliased Poll_Array :=
              [(Fd => From_It (0), Events => Can_Read, others => <>),
               (Fd => Told (0), Events => Can_Read, others => <>),
               (Fd => To_It (1), Events => Can_Write, others => <>)];
            Left : constant Long_Long_Integer := Deadline - Now_Ms;
            N    : long;
            Ended : int;
         begin
            if Left <= 0 then
               Stop (Time);
            end if;
            if Poll (P (1)'Access, 3, int (Long_Long_Integer'Max (0, Long_Long_Integer'Min (Left, 5)))) > 0 then
               if P (1).Revents /= 0 and then not Take_Output then
                  Close_End (From_It (0));
               end if;
               if P (2).Revents /= 0 and then not Take_Status then
                  Close_End (Told (0));
               end if;
               if P (3).Revents /= 0 then
                  N := C_Write (To_It (1), Input (Input'First + Sent)'Address, size_t (Input'Length - Sent));
                  if N > 0 then
                     Sent := Sent + Natural (N);
                  end if;
                  if N <= 0 or else Sent = Input'Length then
                     Close_End (To_It (1));
                  end if;
               end if;
            end if;
            Ended := Wait4 (Pid, Code'Access, No_Hang, Used'Access);
            exit when Ended /= 0;
            declare
               KB : constant Long_Long_Integer := Resident_KB (Pid);
            begin
               if KB > Memory_Bytes / 1024 then
                  Stop ((if KB = Long_Long_Integer'Last then Fault else Memory));
               end if;
            end;
         end;
      end loop;
      --  What it had written when it ended.
      while From_It (0) >= 0 and then Take_Output loop
         null;
      end loop;
      while Told (0) >= 0 and then Take_Status loop
         null;
      end loop;
      Close_End (To_It (1));
      Close_End (From_It (0));
      Close_End (Told (0));
      Was_Pipe := Signal (Sig_Pipe, Was_Pipe);

      R.Elapsed_Ms := Natural (Long_Long_Integer'Min (Now_Ms - Begun, Long_Long_Integer (Natural'Last)));
      R.Peak_Kbytes := Natural (long'Min (long'Max (Used.Max_Kbytes, 0), long (Natural'Last)));
      R.Output := new String'(Out_Text (1 .. Out_Length));
      declare
         Died      : constant int := Code mod 128;      --  the signal that ended it, or 0
         Head      : constant Natural := Locked'Length + 1;
         Was_Locked : constant Boolean := Status_Length >= Head and then Status (1 .. Head) = Locked & ASCII.LF;
         Rest      : constant String := (if Was_Locked then Status (Head + 1 .. Status_Length)
                                         else Status (1 .. Status_Length));
         Word_End  : Natural := Rest'First - 1;
      begin
         while Word_End < Rest'Last and then Rest (Word_End + 1) /= ' ' loop
            Word_End := Word_End + 1;
         end loop;
         declare
            Word : constant String := Rest (Rest'First .. Word_End);
            Said : constant String := Rest (Natural'Min (Word_End + 2, Rest'Last + 1) .. Rest'Last);

            procedure Set (V : Verdict; Why : Stop_Reason; M : String) is
            begin
               R.Outcome := V;
               R.Reason := Why;
               R.Message := new String'(M);
            end Set;
         begin
            if Reason = Time or else Died = Sig_CPU then
               Set (Stopped, Time, "took longer than" & Within.Time_Ms'Image & " ms");
            elsif Reason = Memory then
               Set (Stopped, Memory, "used more than" & Within.Memory_MB'Image & " MB of memory");
            elsif Reason = Output then
               Set (Stopped, Output, "wrote more than" & Within.Output_KB'Image & " KB");
            elsif Died = Sig_Sys then
               Set (Stopped, Forbidden, "tried something the sandbox does not allow");
            elsif Reason /= None or else Died /= 0 then
               Set (Stopped, Fault, "the guest crashed (signal" & Died'Image & ")");
            elsif not Was_Locked then
               Set (Not_Run, None, (if Rest = "" then "cannot start " & Program else Rest));
            elsif Word = "COMPLETED" then
               Set (Finished, None, "");
            elsif Word = "OWN_ERROR" then
               Set (Failed, None, Said);
            elsif Word = "OUT_OF_MEMORY" then
               Set (Stopped, Memory, Said);
            else
               Set (Stopped, Fault, (if Said = "" then "the guest ended without a word" else Said));
            end if;
         end;
      end;
      declare
         procedure Free is new Ada.Unchecked_Deallocation (String, Byte_Text);
      begin
         Free (Out_Text);
      end;
   end Run;

   ------------------------------------------------------------------------
   --  Showing it
   ------------------------------------------------------------------------

   --  The character at T (K) and where it ends; C = -1: not UTF-8.
   procedure Decode (T : String; K : Positive; C : out Integer; Last : out Positive) is
      B    : constant Natural := Character'Pos (T (K));
      More : constant Natural := (case B is when 16#C2# .. 16#DF# => 1, when 16#E0# .. 16#EF# => 2,
                                     when 16#F0# .. 16#F4# => 3, when others => 0);
   begin
      Last := K;
      if B < 128 then
         C := B;
         return;
      end if;
      C := -1;
      if More = 0 or else T'Last - K < More then
         return;
      end if;
      declare
         V : Natural := B mod 2 ** (6 - More);
      begin
         for J in 1 .. More loop
            if Character'Pos (T (K + J)) not in 128 .. 191 then
               return;
            end if;
            V := V * 64 + Character'Pos (T (K + J)) - 128;
         end loop;
         if V < (case More is when 1 => 128, when 2 => 16#800#, when others => 16#1_0000#)
           or else V in 16#D800# .. 16#DFFF# or else V > 16#10_FFFF#
         then
            return;
         end if;
         C := V;
         Last := K + More;
      end;
   end Decode;

   --  Nothing to see, or changes how what is around it looks. (Not the two
   --  joiners, 200C and 200D: languages and emoji need them.)
   function Unseen (C : Integer) return Boolean is
     (C in -1 | 0 .. 31 | 127 .. 159 | 16#61C# | 16#200B# | 16#200E# .. 16#200F# | 16#2028# .. 16#202E#
           | 16#2060# .. 16#206F# | 16#FEFF# | 16#FFF9# .. 16#FFFB# | 16#E0000# .. 16#E007F#);

   Replacement : constant String := Character'Val (16#EF#) & Character'Val (16#BF#) & Character'Val (16#BD#);

   function Plain (T : String; One_Line : Boolean := False) return String is
      R    : Byte_Text := new String (1 .. 3 * T'Length);
      N    : Natural := 0;
      K    : Positive := T'First;
      C    : Integer;
      Last : Positive;
      procedure Free is new Ada.Unchecked_Deallocation (String, Byte_Text);

      procedure Add (S : String) is
      begin
         R (N + 1 .. N + S'Length) := S;
         N := N + S'Length;
      end Add;
   begin
      while K <= T'Last loop
         Decode (T, K, C, Last);
         if Unseen (C) and then (One_Line or else C not in 9 | 10) then
            Add (Replacement);
         else
            Add (T (K .. Last));
         end if;
         K := Last + 1;
      end loop;
      return S : constant String := R (1 .. N) do
         Free (R);
      end return;
   end Plain;

   function JSON (T : String) return String is
      R    : Byte_Text := new String (1 .. 12 * T'Length + 2);
      N    : Natural := 0;
      K    : Positive := T'First;
      C    : Integer;
      Last : Positive;
      Hex  : constant String := "0123456789abcdef";
      procedure Free is new Ada.Unchecked_Deallocation (String, Byte_Text);

      procedure Add (S : String) is
      begin
         R (N + 1 .. N + S'Length) := S;
         N := N + S'Length;
      end Add;

      procedure Escape (U : Natural) is
      begin
         Add ("\u" & Hex (U / 4096 + 1) & Hex (U / 256 mod 16 + 1) & Hex (U / 16 mod 16 + 1) & Hex (U mod 16 + 1));
      end Escape;
   begin
      Add ("""");
      while K <= T'Last loop
         Decode (T, K, C, Last);
         if C = -1 then
            Add ("\ufffd");
         elsif C >= 16#1_0000# and then Unseen (C) then
            Escape (16#D800# + (C - 16#1_0000#) / 1024);
            Escape (16#DC00# + (C - 16#1_0000#) mod 1024);
         elsif Unseen (C)
           or else (C < 128 and then Character'Val (C) in '"' | '\' | '<' | '>' | '&' | ''')
         then
            Escape (C);
         else
            Add (T (K .. Last));
         end if;
         K := Last + 1;
      end loop;
      Add ("""");
      return S : constant String := R (1 .. N) do
         Free (R);
      end return;
   end JSON;

end Sandbox;
