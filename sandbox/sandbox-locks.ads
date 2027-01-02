--  What a process gives up for good before it runs a script it does not
--  trust: Linux's seccomp and Landlock, as pledge and unveil on OpenBSD.
--  Nothing undoes either one, and neither needs to be root. x86-64 only.
package Sandbox.Locks is

   --  Small things first: no new privileges, no core file, no reading of
   --  this process by others like it, no more files to open, an end when the
   --  parent's comes; a stack of 64 MB; at most CPU_Seconds of processor time and Memory
   --  bytes of addresses more than now (a last resort: see Sandbox).
   procedure Settle (CPU_Seconds, Memory : Long_Long_Integer; Ok : out Boolean);

   --  Landlock: no file and no folder can be opened, made, changed or run,
   --  and no TCP port used, whatever this process asks.
   procedure Deny_Files (Ok : out Boolean);

   --  Seccomp: the system calls left are reading descriptor 0, writing 1
   --  and 2, memory that is not code, the clock, and the end. Any other kills
   --  the process there and then (SIGSYS).
   procedure Deny_Calls (Ok : out Boolean);

end Sandbox.Locks;
