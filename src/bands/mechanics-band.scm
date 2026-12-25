;;; Typed into all.com in lib/scmutils: mechanics.com, the scmutils band.
;;; scmutils is loaded as its load.scm does, but without Edwin and X11,
;;; then windows.scm (its settings for Windows).
(let ((load-option*
       (let ((load-option load-option))
	 (lambda (name #!optional no-error?)
	   (if (not (memq name '(edwin x11 x11-screen)))
	       (load-option name no-error?))))))
  (fluid-let ((load-option load-option*))
    (load "load")))
(load "windows" user-generic-environment)

;;; scmutils-sources.fasl, in which ide.scm finds scmutils' definitions
;;; (for M-., the editors and (source 'name)): ((file-name . text) ...) for
;;; scmutils' source files, as all-band.scm makes runtime-sources.fasl.
(define scmutils-sources
  ((access ide-source-files
	   (access ide-environment (->environment '(runtime emacs-interface))))
   (pwd)))
(fasdump scmutils-sources "../scmutils-sources.fasl")

;;; The line editor colours procedures: it learns from the sources which of
;;; scmutils' procedures return procedures, and which operands they call,
;;; and may expand scmutils' macros (src/repl/names.scm).
(let ((editor
       (access line-editor-environment (->environment '(runtime emacs-interface))))
      (environments
       (list user-generic-environment scmutils-base-environment)))
  (for-each (access trust-macros! editor) environments)
  ((access learn-sources! editor)
   (map cdr scmutils-sources)
   environments
   ;; (D f) calls f and can be called; ((partial i) f) likewise.
   '((D ((0 . 1)) ())
     (derivative ((0 . 1)) ())
     (partial () ((0 . 1)) ())
     (literal-function () ()))
   '(+ - * / negate square cube expt)))
(set! scmutils-sources)

(disk-save "../mechanics.com")
