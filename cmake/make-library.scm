;;; Typed into MIT's Unix band by make-library.cmake, which fills in the
;;; file names: compile the runtime files of this repository that the
;;; release lacks or has otherwise, and make the package descriptions
;;; for Windows (os-type nt).

(set-working-directory-pathname! (car (command-line-arguments)))
(load-option '*parser)			;its macros, as in runtime.sf
(with-working-directory-pathname "runtime"
  (lambda ()
    (fluid-let ((sf/default-syntax-table (->environment '(runtime))))
      (for-each sf '(@RUNTIME_FILES@)))))
(load-option 'cref)
(with-working-directory-pathname "runtime"
  (lambda ()
    (cref/generate-constructors "runtime" 'nt)
    (for-each compile-bin-file '(@RUNTIME_FILES@))))
(for-each (lambda (dir)
	    (with-working-directory-pathname dir
	      (lambda ()
		(let ((pkg (car (directory-read "*.pkg"))))
		  (cref/generate-constructors (pathname-name pkg) 'nt)))))
	  '(@SUBSYSTEMS@))
