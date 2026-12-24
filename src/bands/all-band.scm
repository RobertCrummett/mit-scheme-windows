;;; Typed into runtime.com: all.com, the band of mit-scheme.exe, is the
;;; runtime with the compiler, sf, the load options that need no files
;;; at run time, and the REPL line editor (src/repl, copied to ../repl;
;;; it switches itself on when Scheme starts on a terminal).
(load-option 'compiler)
(load-option 'sf)
(for-each load-option
	  '(format subprocess synchronous-subprocess regular-expression
	    mime-codec ordered-vector stepper arithmetic-interface cref))
(cf "../repl/styles")
(cf "../repl/screen")
(cf "../repl/line-edit")
(cf "../repl/names")
(load "../repl/install")
(disk-save "all.com")
