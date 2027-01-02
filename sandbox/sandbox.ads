--  Runs something nobody trusts, and says what came of it before anyone is
--  shown anything. It stands alone: what runs inside (the guest: a script
--  engine, a decoder ...) is the program's own, given to Inside. Interpres
--  is one guest (tests/run_sandboxed.adb).
--
--  The guest runs in a process of its own, which gives up files, the
--  network, other programs and all but 19 system calls before it sees
--  its input (Sandbox.Locks: all that is particular to a system) and is
--  stopped from here when it takes too long, too much memory or says too
--  much. When a lock cannot be put on, the guest does not run.
--
--  What this does not say is that the output is true or harmless: it is
--  whatever the guest chose to print.
package Sandbox is

   subtype Output_Limit is Positive range 1 .. 65_536;

   type Limits is record
      Time_Ms    : Positive := 5_000;
      Memory_MB  : Positive := 256;
      Output_KB  : Output_Limit := 1_024;
      --  Run without Landlock where the kernel has none (before 5.13):
      --  seccomp alone still leaves no way to name a file.
      Without_Landlock : Boolean := False;
   end record;

   Max_Input : constant := 16 * 2**20;    --  bytes

   type Verdict is
     (Finished,      --  ran to its end
      Failed,        --  an error of its own, as the guest tells it
      Stopped,       --  taken down: Reason
      Not_Run);      --  the sandbox could not be made (Message says why)

   type Stop_Reason is
     (None,
      Time,
      Memory,
      Output,        --  more than the limit: Result.Output is the start of it
      Forbidden,     --  a system call the locks deny: the guest is not doing what it should
      Fault);        --  the guest crashed, or found itself broken

   type Byte_Text is access String;

   type Result is record
      Outcome      : Verdict := Not_Run;
      Reason       : Stop_Reason := None;
      Message      : Byte_Text;       --  bytes the guest may have chosen, as they came
      Output       : Byte_Text;       --  the same
      Elapsed_Ms   : Natural := 0;
      Peak_Kbytes  : Natural := 0;
   end record;

   --  Program is an executable whose main calls an instance of Inside
   --  first; it is started again for each run (/proc/self/exe: the one this
   --  is called from). Input is what its guest is given.
   procedure Run (Input : String; Within : Limits; R : out Result; Program : String := "/proc/self/exe");

   --  How a guest says its run ended.
   type Guest_End is (Completed, Own_Error, Out_Of_Memory, Broken);

   --  Does nothing in a process that Run did not start. In one it did, the
   --  locks are put on, the guest run, and the process ends: this does not
   --  return. Prepare comes before the locks (and before the input is there
   --  to be seen); the guest prints on standard output.
   generic
      with procedure Prepare;
      with procedure Guest (Input : String; Ended : out Guest_End; Message : out String; Last : out Natural);
   procedure Inside;

   --  T as plain text that is safe to show in a terminal: what could move
   --  the cursor, change the order of the text or is not UTF-8 is U+FFFD.
   --  New lines and tabs stay, unless One_Line.
   function Plain (T : String; One_Line : Boolean := False) return String;

   --  T as a JSON string, quotes and all, safe inside HTML too.
   function JSON (T : String) return String;

end Sandbox;
