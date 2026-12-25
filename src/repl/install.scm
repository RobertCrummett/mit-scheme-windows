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

(let ((directory (directory-pathname (current-load-pathname)))
      (emacs-interface (->environment '(runtime emacs-interface))))
  (define (environment-with parent . files) ;a new one, extending PARENT
    (let ((env (extend-top-level-environment parent)))
      (parameterize ((param:suppress-loading-message? #t))
	(for-each (lambda (file) (load (merge-pathnames file directory) env))
		  files))
      env))

  (let ((editor (environment-with emacs-interface
				  "styles" "screen" "line-edit" "names")))
    ;; For mechanics-band.scm, which teaches it scmutils' procedures.
    (environment-define emacs-interface 'line-editor-environment editor)
    (let ((restart! (environment-lookup editor 'line-editor:restart!)))
      (add-event-receiver! event:after-restore
	(lambda ()
	  ;; Starting Scheme must not fail because of the editor.
	  (call-with-current-continuation
	    (lambda (k)
	      (with-exception-handler
		  (lambda (condition) condition (k #f))
		restart!))))))

    (let ((ide (environment-with system-global-environment "ide-system" "ide")))
      ;; For all-band.scm, which writes runtime-sources.fasl with it.
      (environment-define emacs-interface 'ide-environment ide)
      (for-each (lambda (name)
		  (environment-define system-global-environment name
				      (environment-lookup ide name)))
		(environment-lookup ide 'ide-exports))
      ((environment-lookup ide 'initialize-ide!)))

    (let ((lsp (environment-with editor "ide-check" "lsp")))
      ;; For --lsp (runtime/command-line.scm).
      (environment-define emacs-interface 'lsp-serve
			  (environment-lookup lsp 'lsp-serve)))

    (let ((slynk (environment-with (->environment '(runtime swank)) "slynk")))
      (environment-define system-global-environment 'start-slynk
			  (environment-lookup slynk 'start-slynk)))))
