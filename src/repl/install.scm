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
