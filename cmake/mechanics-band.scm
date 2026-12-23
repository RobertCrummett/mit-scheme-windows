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
(disk-save "../mechanics.com")
