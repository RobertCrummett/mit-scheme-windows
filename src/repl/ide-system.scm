;;;; This port's part of ide.scm: Windows
;;; ide.scm is the same in the macOS port; what differs between the
;;; systems is here, loaded first into the same environment.

;;; The folder where ide.scm writes the sources that the library carries
;;; (scmutils' and the runtime's), so that editors can open them as files.
(define (ide-cache-directory)
  (let ((base (or (get-environment-variable "LOCALAPPDATA")
		  (get-environment-variable "APPDATA"))))
    (and base
	 (merge-pathnames "MIT-Scheme\\sources\\"
			  (pathname-as-directory base)))))

;;; Those files are read-only: they are copies, and editing one changes
;;; nothing.  (The read-only attribute, which must be cleared before the
;;; file can be deleted.)
(define (ide-file-read-only! pathname)
  (set-file-modes! pathname (fix:or (file-modes pathname) 1)))

(define (ide-file-writable! pathname)
  (set-file-modes! pathname (fix:andc (file-modes pathname) 1)))
