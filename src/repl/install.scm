;;;; Build the REPL line editor into a band
;;; src/bands/all-band.scm compiles the files next to this one and loads
;;; this before saving all.com, from which mechanics.com is made too.
;;; The editor (line-edit.scm) goes into an environment of its own,
;;; extending the package that can see the console port's internals, with
;;; - styles.scm: how text looks;
;;; - screen.scm: records the session, and shows it again when the styles
;;;   change;
;;; - names.scm: finds what the names in the input are.
;;; Only `line-editor' is added globally.  Whenever the band starts, the
;;; editor decides again whether to be on: only when the console's input
;;; and output are both a terminal (not a pipe or a file, and not
;;; TERM=dumb or Emacs's comint), and not with --emacs, --batch-mode or
;;; MITSCHEME_PLAIN_REPL=1.  (line-editor #f) turns it off for the
;;; session, (line-editor #t) on again.
;;; Then ide.scm, the core of the editors' servers, with ide-system.scm,
;;; in an environment of its own; its procedures are added globally.
;;; Then the language server (--lsp), lsp.scm with ide-check.scm, which
;;; reads and checks a file without running it, in an environment
;;; extending the editor's, whose scanner and indentation it uses.
;;; Then SLY's server, slynk.scm, in an environment extending swank.scm's
;;; package, whose messages, debugger and inspector it uses; start-slynk
;;; is added globally.

(let ((env (extend-top-level-environment
	    (->environment '(runtime emacs-interface)))))
  (parameterize ((param:suppress-loading-message? #t))
    (let ((directory (directory-pathname (current-load-pathname))))
      (load (merge-pathnames "styles" directory) env)
      (load (merge-pathnames "screen" directory) env)
      (load (merge-pathnames "line-edit" directory) env)
      (load (merge-pathnames "names" directory) env)))
  ;; For mechanics-band.scm, which teaches it scmutils' procedures.
  (environment-define (->environment '(runtime emacs-interface))
		      'line-editor-environment
		      env)
  (let ((restart! (environment-lookup env 'line-editor:restart!)))
    (add-event-receiver! event:after-restore
      (lambda ()
	;; Starting Scheme must not fail because of the editor.
	(call-with-current-continuation
	  (lambda (k)
	    (with-exception-handler
		(lambda (condition) condition (k #f))
	      restart!)))))))

(let ((env (extend-top-level-environment system-global-environment)))
  (parameterize ((param:suppress-loading-message? #t))
    (let ((directory (directory-pathname (current-load-pathname))))
      (load (merge-pathnames "ide-system" directory) env)
      (load (merge-pathnames "ide" directory) env)))
  ;; For all-band.scm, which writes runtime-sources.fasl with it.
  (environment-define (->environment '(runtime emacs-interface))
		      'ide-environment
		      env)
  (for-each (lambda (name)
	      (environment-define system-global-environment name
				  (environment-lookup env name)))
	    (environment-lookup env 'ide-exports))
  ((environment-lookup env 'initialize-ide!)))

(let ((env (extend-top-level-environment
	    (environment-lookup (->environment '(runtime emacs-interface))
				'line-editor-environment))))
  (parameterize ((param:suppress-loading-message? #t))
    (let ((directory (directory-pathname (current-load-pathname))))
      (load (merge-pathnames "ide-check" directory) env)
      (load (merge-pathnames "lsp" directory) env)))
  ;; For --lsp (runtime/command-line.scm).
  (environment-define (->environment '(runtime emacs-interface))
		      'lsp-serve
		      (environment-lookup env 'lsp-serve)))

(let ((env (extend-top-level-environment (->environment '(runtime swank)))))
  (parameterize ((param:suppress-loading-message? #t))
    (load (merge-pathnames "slynk" (directory-pathname (current-load-pathname)))
	  env))
  (environment-define system-global-environment 'start-slynk
		      (environment-lookup env 'start-slynk)))
