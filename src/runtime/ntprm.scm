#| -*-Scheme-*-

Copyright (C) 1986, 1987, 1988, 1989, 1990, 1991, 1992, 1993, 1994,
    1995, 1996, 1997, 1998, 1999, 2000, 2001, 2002, 2003, 2004, 2005,
    2006, 2007, 2008, 2009, 2010, 2011, 2012, 2013, 2014, 2015, 2016,
    2017, 2018, 2019, 2020, 2021, 2022 Massachusetts Institute of
    Technology

This file is part of MIT/GNU Scheme.

MIT/GNU Scheme is free software; you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation; either version 2 of the License, or (at
your option) any later version.

MIT/GNU Scheme is distributed in the hope that it will be useful, but
WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
General Public License for more details.

You should have received a copy of the GNU General Public License
along with MIT/GNU Scheme; if not, write to the Free Software
Foundation, Inc., 51 Franklin St, Fifth Floor, Boston, MA 02110-1301,
USA.

|#

;;;; Miscellaneous Win32 Primitives
;;; package: (runtime os-primitives)

(declare (usual-integrations))

;;; FILENAME made absolute, as the file primitives take it.
(define (primitive-filename filename)
  (string-for-primitive (->namestring (merge-pathnames filename))))

(define (file-modes filename)
  ((ucode-primitive file-modes 1)
   (primitive-filename filename)))

(define (set-file-modes! filename modes)
  ((ucode-primitive set-file-modes! 2)
   (primitive-filename filename)
   modes))

(define-integrable nt-file-mode/read-only  #x001)
(define-integrable nt-file-mode/hidden     #x002)
(define-integrable nt-file-mode/system     #x004)
(define-integrable nt-file-mode/directory  #x010)
(define-integrable nt-file-mode/archive    #x020)
(define-integrable nt-file-mode/normal     #x080)
(define-integrable nt-file-mode/temporary  #x100)
(define-integrable nt-file-mode/compressed #x800)

(define (file-attributes-direct filename)
  ((ucode-primitive file-attributes 1)
   (primitive-filename filename)))

(define (file-attributes-indirect filename)
  ((ucode-primitive file-attributes-indirect 1)
   (primitive-filename filename)))

(define-structure (file-attributes (type vector)
				   (constructor #f)
				   (conc-name file-attributes/))
  (type #f read-only #t)
  (n-links #f read-only #t)
  (uid #f read-only #t)
  (gid #f read-only #t)
  (access-time #f read-only #t)
  (modification-time #f read-only #t)
  (change-time #f read-only #t)
  (length #f read-only #t)
  (mode-string #f read-only #t)
  (inode-number #f read-only #t)
  (modes #f read-only #t))

(define (file-length filename)
  (let ((attrs (file-attributes-direct filename)))
    (if (not attrs)
	(error:bad-range-argument filename 'file-length))
    (file-attributes/length attrs)))

(define (copy-file from to)
  ((ucode-primitive nt-copy-file 2)
   (primitive-filename from)
   (primitive-filename to)))

(define (file-modification-time-direct filename)
  ((ucode-primitive file-mod-time 1)
   (primitive-filename filename)))

(define (file-modification-time-indirect filename)
  ((ucode-primitive file-mod-time-indirect 1)
   (primitive-filename filename)))

(define file-modification-time
  file-modification-time-indirect)

(define (file-access-time-direct filename)
  ((ucode-primitive file-access-time 1)
   (primitive-filename filename)))

(define (file-access-time-indirect filename)
  ((ucode-primitive file-access-time-indirect 1)
   (primitive-filename filename)))

(define file-access-time
  file-access-time-indirect)

(define (set-file-times! filename access-time modification-time)
  ((ucode-primitive set-file-times! 3)
   (primitive-filename filename)
   (or access-time (file-access-time-direct filename))
   (or modification-time (file-modification-time-direct filename))))

(define (file-time->local-decoded-time time)
  (universal-time->local-decoded-time (file-time->universal-time time)))

(define (file-time->global-decoded-time time)
  (universal-time->global-decoded-time (file-time->universal-time time)))

(define (decoded-time->file-time dt)
  (universal-time->file-time (decoded-time->universal-time dt)))

(define decode-file-time file-time->local-decoded-time)
(define encode-file-time decoded-time->file-time)

(define (file-time->universal-time time) (+ time epoch))
(define (universal-time->file-time time) (- time epoch))

;;; The registry's HKEY_CLASSES_ROOT\.SUFFIX "Content Type".
(define (os/suffix-mime-type suffix)
  (let ((classes
	 (cdr (assoc "HKEY_CLASSES_ROOT"
		     ((ucode-primitive win32-predefined-registry-keys 0)))))
	(cell (weak-cons #f #f)))	;the primitive puts the key in its cdr
    ((ucode-primitive win32-open-registry-key 3)
     classes (string-for-primitive (string-append "." suffix)) cell)
    (let ((key (weak-cdr cell)))
      (and key
	   (dynamic-wind
	    (lambda () unspecific)
	    (lambda ()
	      (let ((value
		     ((ucode-primitive win32-query-registry-value 2)
		      key "Content Type")))
		(and value
		     (eqv? 1 (car value))	;REG_SZ
		     (cdr value))))
	    (lambda ()
	      ((ucode-primitive win32-close-registry-key 1) key)))))))

;;; Windows compares the names of environment variables as it upcases
;;; them, a character at a time.  So does this table, quickly for ASCII:
;;; a string-ci table folds every name with all of Unicode's case rules,
;;; and Scheme's start fills it with the whole environment.  (Without a
;;; comparator: the first table is made before comparators work.)
(define (os/make-env-cache)
  (make-hash-table*
   (make-hash-table-type env-name-hash env-name=? #f
			 hash-table-entry-type:strong)))

(define (env-name-code char)
  (let ((n (char->integer char)))
    (cond ((fix:< n #x61) n)
	  ((fix:< n #x7B) (fix:- n #x20))	;a-z
	  ((fix:< n #x80) n)
	  (else (char->integer (char-upcase char))))))

(define (env-name=? a b)
  (let ((n (string-length a)))
    (and (fix:= n (string-length b))
	 (let loop ((i 0))
	   (or (fix:= i n)
	       (and (fix:= (env-name-code (string-ref a i))
			   (env-name-code (string-ref b i)))
		    (loop (fix:+ i 1))))))))

(define (env-name-hash name #!optional modulus)
  (let ((n (string-length name)))
    (let loop ((i 0) (h 0))
      (if (fix:< i n)
	  (loop (fix:+ i 1)
		(fix:and (fix:+ (fix:* h 31) (env-name-code (string-ref name i)))
			 #xFFFFFF))
	  (if (default-object? modulus) h (fix:remainder h modulus))))))

(define (current-home-directory)
  (or (existing-directory (get-environment-variable "HOME"))
      (existing-directory (get-environment-variable "USERPROFILE"))
      (let ((drive (get-environment-variable "HOMEDRIVE"))
	    (path (get-environment-variable "HOMEPATH")))
	(and drive
	     path
	     (existing-directory (string-append drive path))))
      (nt/system-root-directory)))

(define (current-user-name)
  (or (get-environment-variable "USERNAME")
      (pathname-name (directory-pathname-as-file (current-home-directory)))
      (error "Unable to determine current user name.")))

;;; Another user's home is beside ours, as in C:\Users.
(define (user-home-directory user-name)
  (let ((home (current-home-directory)))
    (if (string-ci=? user-name (current-user-name))
	home
	(or (existing-directory
	     (merge-pathnames user-name
			      (directory-pathname
			       (directory-pathname-as-file home))))
	    (error "Can't find user's home directory:" user-name)))))

(define (existing-directory name)	;a string or a pathname
  (and name
       (not (equal? name ""))
       (file-directory? name)
       (pathname-as-directory (merge-pathnames name))))

(define (temporary-file-pathname #!optional directory transformer)
  (let ((root
	 (merge-pathnames "_scm_tmp"
			  (if (or (default-object? directory) (not directory))
			      (temporary-directory-pathname)
			      (pathname-as-directory directory))))
	(transformer
	 (if (or (default-object? transformer) (not transformer))
	     identity-procedure
	     (begin
	       (guarantee unary-procedure? transformer 'temporary-file-pathname)
	       transformer))))
    (let loop ((ext 0))
      (let ((pathname
	     (transformer (pathname-new-type root (number->string ext)))))
	(if (allocate-temporary-file pathname)
	    pathname
	    (begin
	      (if (> ext 999)
		  (error "Can't find unique temporary pathname:" root))
	      (loop (+ ext 1))))))))

(define (temporary-directory-pathname)
  (let ((try-directory
	 (lambda (directory)
	   (let ((directory
		  (pathname-as-directory (merge-pathnames directory))))
	     (and (file-directory? directory)
		  (file-writeable? directory)
		  directory)))))
    (let ((try-variable
	   (lambda (name)
	     (let ((value (get-environment-variable name)))
	       (and value
		    (try-directory value)))))
	  (try-system-directory
	   (lambda (directory)
	     (try-directory
	      (merge-pathnames directory (nt/system-root-directory))))))
      (or (try-variable "TMPDIR")
	  (try-variable "TEMP")
	  (try-variable "TMP")
	  (try-system-directory "\\temp")
	  (try-system-directory "\\tmp")
	  (try-system-directory "")
	  (try-directory ".")
	  (error "Can't find temporary directory.")))))

(define (nt/system-root-directory)
  (let ((trydir
	 (lambda (directory)
	   (and directory
		(file-directory? directory)
		directory))))
    (let ((sysroot
	   (or (trydir (get-environment-variable "SystemRoot"))
	       (trydir (get-environment-variable "windir"))
	       (trydir (get-environment-variable "winbootdir")))))
      (if (not sysroot)
	  (error "Unable to find Windows system root."))
      (pathname-new-directory (pathname-as-directory sysroot) '(absolute)))))

;;; Text files have CRLF line endings; reading also takes bare LF.
(define (file-line-ending pathname)
  pathname
  'crlf)

(define (default-line-ending)
  'crlf)

(define (init-file-specifier->pathname specifier)
  (guarantee init-file-specifier? specifier 'init-file-specifier->pathname)
  (merge-pathnames (apply string-append
			  (cons ".mit-scheme"
				(append-map (lambda (string) (list "/" string))
					    specifier)))
		   (user-homedir-pathname)))

;;;; Subprocess/Shell Support

(define nt/hide-subprocess-windows? #t)


(define (os/make-subprocess filename arguments environment working-directory
			    ctty stdin stdout stderr)
  ;; A string names a terminal to control, which Windows does not have;
  ;; the numbers for background and foreground processes do not matter.
  (if (string? ctty)
      (error "Can't manipulate controlling terminal of subprocess:" ctty))
  ((ucode-primitive nt-make-subprocess 8)
   (string-for-primitive filename)
   (string-for-primitive (command-line (vector->list arguments)))
   (and environment
	(string-for-primitive (environment-block (vector->list environment))))
   (and working-directory (string-for-primitive working-directory))
   stdin
   stdout
   stderr
   (vector nt/hide-subprocess-windows?)))

;;; The variables as Windows wants them: sorted by name, each ended by a
;;; null character.
(define (environment-block bindings)
  (define (name binding)
    (let ((index (string-search-forward "=" binding 1)))
      (if index (string-head binding index) binding)))
  (call-with-output-string
    (lambda (port)
      (for-each (lambda (binding)
		  (write-string binding port)
		  (write-char #\null port))
		(sort bindings
		      (lambda (b1 b2) (string-ci<? (name b1) (name b2))))))))

;;; One command line, which the program's C runtime splits back into the
;;; same arguments (the rules of CommandLineToArgvW): an argument with
;;; white space or a quote, or an empty one, is quoted; a quote in it is
;;; escaped with a backslash; backslashes before a quote are doubled.
(define (command-line arguments)
  (call-with-output-string
    (lambda (port)
      (let loop ((arguments arguments) (first? #t))
	(if (pair? arguments)
	    (begin
	      (if (not first?) (write-char #\space port))
	      (let ((argument (car arguments)))
		(if (verbatim-argument? argument)
		    (write-string (verbatim-argument-string argument) port)
		    (write-argument argument port)))
	      (loop (cdr arguments) #f)))))))

(define (write-argument string port)
  (define (backslashes n)
    (write-string (make-string n #\\) port))
  (if (and (fix:> (string-length string) 0)
	   (not (string-find-first-index
		 (lambda (char)
		   (memv char '(#\space #\tab #\newline #\x0b #\")))
		 string)))
      (write-string string port)
      (begin
	(write-char #\" port)
	(let loop ((chars (string->list string)) (n 0))
	  (cond ((null? chars)
		 (backslashes (* 2 n)))
		((char=? #\\ (car chars))
		 (loop (cdr chars) (+ n 1)))
		((char=? #\" (car chars))
		 (backslashes (+ (* 2 n) 1))
		 (write-char #\" port)
		 (loop (cdr chars) 0))
		(else
		 (backslashes n)
		 (write-char (car chars) port)
		 (loop (cdr chars) 0))))
	(write-char #\" port))))

;;; cmd.exe does not undo that quoting: with /s it takes the rest of its
;;; command line, less the first and last quote, as the command.  So the
;;; command of run-shell-command goes in as it is.
(define-record-type <verbatim-argument>
    (verbatim-argument string)
    verbatim-argument?
  (string verbatim-argument-string))

(define (os/find-program program default-directory #!optional exec-path error?)
  (let ((namestring
	 (let* ((exec-path
		 (if (default-object? exec-path)
		     (os/exec-path)
		     exec-path))
		(try
		 (let ((types (os/executable-pathname-types)))
		   (lambda (pathname)
		     (let ((type (pathname-type pathname)))
		       (if type
			   (and (member type types file-name=?)
				(file-exists? pathname)
				(->namestring pathname))
			   (let loop ((types types))
			     (and (pair? types)
				  (let ((p
					 (pathname-new-type pathname
							    (car types))))
				    (if (file-exists? p)
					(->namestring p)
					(loop (cdr types)))))))))))
		(try-dir
		 (lambda (directory)
		   (try (merge-pathnames program directory)))))
	   (if (pathname-absolute? program)
	       (try program)
	       (or (let ((ns (nt/scheme-executable-pathname)))
		     (and ns
			  (try-dir (directory-pathname ns))))
		   (if (not default-directory)
		       (let loop ((path exec-path))
			 (and (pair? path)
			      (or (and (pathname-absolute? (car path))
				       (try-dir (car path)))
				  (loop (cdr path)))))
		       (let ((default-directory
			       (merge-pathnames default-directory)))
			 (let loop ((path exec-path))
			   (and (pair? path)
				(or (try-dir
				     (merge-pathnames (car path)
						      default-directory))
				    (loop (cdr path))))))))))))
    (if (and (not namestring)
	     (if (default-object? error?) #t error?))
	(error "Can't find program:" (->namestring program)))
    namestring))

(define (os/exec-path)
  (os/parse-path-string
   (let ((path (get-environment-variable "PATH")))
     (if (not path)
	 (error "Can't find PATH environment variable."))
     path)))

(define (os/parse-path-string string)
  (map (lambda (string)
	 (let ((input (open-input-string string))
	       (output (open-output-string)))
	   (let loop ()
	     (let ((char (read-char input)))
	       (cond ((eof-object? char)
		      (pathname-as-directory (get-output-string! output)))
		     ((or (char=? char #\")
			  (and (char=? char #\\)
			       (eqv? (peek-char input) #\\)))
		      (loop))
		     (else
		      (write-char char output)
		      (loop)))))))
       (burst-string string #\; #t)))

(define (nt/scheme-executable-pathname)
  (string-from-primitive ((ucode-primitive nt-program-pathname 0))))

(define (os/shell-file-name)
  ;; Not SHELL, which Git Bash and MSYS2 set to their bash: the command
  ;; is given to it as cmd.exe takes it.
  (or (get-environment-variable "COMSPEC")
      "cmd.exe"))

(define (os/form-shell-command command)
  ;; /d: without the AutoRun commands of the registry.
  (list "/d" "/s" "/c" (verbatim-argument (string-append "\"" command "\""))))

(define (os/executable-pathname-types)
  ;; PATHEXT's order, less the types that CreateProcess cannot start
  ;; (scripts such as .js need their interpreter).
  (filter-map (lambda (extension)
		(let ((type
		       (string-downcase
			(if (string-prefix? "." extension)
			    (string-tail extension 1)
			    extension))))
		  (and (member type '("com" "exe" "bat" "cmd"))
		       type)))
	      (burst-string (or (get-environment-variable "PATHEXT")
				".COM;.EXE;.BAT;.CMD")
			    #\;
			    #t)))
;;;; SRFI 112

(define (implementation-name) "MIT/GNU Scheme")

(define (implementation-version)
  (get-subsystem-version-string "Release"))

(define (cpu-architecture)
  microcode-id/machine-type)

(define (machine-name)
  (or (get-environment-variable "COMPUTERNAME")
      "unknown"))

(define (os-name)
  "Windows")

(define (os-version)
  microcode-id/operating-system-variant)
