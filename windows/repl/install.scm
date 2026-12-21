;;;; Build the REPL line editor into a band
;;; make-bands.ps1 loads this before saving all.com (and so mechanics.com).
;;; The editor (line-edit next to this file: compiled if make-bands.ps1
;;; has compiled it, else the source) goes into an environment of its
;;; own, extending the package that can see the console port's internals;
;;; only `line-editor' is added globally.  Whenever the band starts, the
;;; editor decides again whether to be on: only when the console's input
;;; and output are both a terminal (not a pipe or a file, and not
;;; TERM=dumb), and not with --emacs, --batch-mode or
;;; MITSCHEME_PLAIN_REPL=1.  (line-editor #f) turns it off for the
;;; session, (line-editor #t) on again.

(let ((env (extend-top-level-environment
	    (->environment '(runtime emacs-interface)))))
  (parameterize ((param:suppress-loading-message? #t))
    (load (merge-pathnames "line-edit"
			   (directory-pathname (current-load-pathname)))
	  env))
  (let ((restart! (environment-lookup env 'line-editor:restart!)))
    (add-event-receiver! event:after-restore
      (lambda ()
	;; Starting Scheme must not fail because of the editor.
	(call-with-current-continuation
	  (lambda (k)
	    (with-exception-handler
		(lambda (condition) condition (k #f))
	      restart!)))))))
