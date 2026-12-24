;;; Typed into runtime.com: all.com, the band of mit-scheme.exe, is the
;;; runtime with the compiler, sf, the load options that need no files
;;; at run time, the REPL line editor (src/repl, copied to ../repl; it
;;; switches itself on when Scheme starts on a terminal), what the
;;; editors' servers ask (ide.scm), the language server (lsp.scm) and SLY's
;;; server (slynk.scm).
(load-option 'compiler)
(load-option 'sf)
(for-each load-option
	  '(format subprocess synchronous-subprocess regular-expression
	    mime-codec ordered-vector stepper arithmetic-interface cref))
(cf "../repl/styles")
(cf "../repl/screen")
(cf "../repl/line-edit")
(cf "../repl/names")
(cf "../repl/ide-system")
(cf "../repl/ide")
(cf "../repl/ide-check")
(cf "../repl/lsp")
(cf "../repl/slynk")
(load "../repl/install")
;;; runtime-sources.fasl, in which ide.scm finds the runtime's definitions:
;;; ((file-name . text) ...) for the runtime's source files.
(fasdump ((access ide-source-files
		  (access ide-environment (->environment '(runtime emacs-interface))))
	  "runtime")
	 "runtime-sources.fasl")
(disk-save "all.com")
