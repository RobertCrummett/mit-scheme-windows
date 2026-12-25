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

;;;; Dos Pathnames (originally based on unxpth version 14.9)
;;; package: (runtime pathname dos)

(declare (usual-integrations))

(add-boot-deps! '(runtime number))

(define sub-directory-delimiters
  ;; Allow forward slashes as well as backward slashes so that
  ;; - improperly-written scripts (e.g. compiler/comp.sf) will work
  ;; - laziness when typing file names since the backward slash
  ;;   must be quoted by another.
  (char-set #\\ #\/))

(define sub-directory-delimiter-string
  "\\")

(define init-file-name "scheme.ini")

(define (make-dos-host-type index)
  (make-host-type index
		  'dos
		  dos/parse-namestring
		  dos/pathname->namestring
		  dos/make-pathname
		  dos/pathname-wild?
		  dos/directory-pathname?
		  dos/directory-pathname
		  dos/file-pathname
		  dos/pathname-as-directory
		  dos/directory-pathname-as-file
		  dos/pathname->truename
		  dos/user-homedir-pathname
		  dos/init-file-pathname
		  dos/pathname-simplify
		  dos/file-name=?
		  dos/file-name-key))

(add-boot-init!
 (lambda ()
   (add-pathname-host-type! 'dos make-dos-host-type)))

;;;; Pathname Parser

;;; Windows port: the parts are kept as written, in their own case, and
;;; the drive's letter is a capital, as Windows shows it.
(define (dos/parse-namestring string host)
  (call-with-values
      (lambda ()
	(parse-device-and-path
	 (map string->immutable
	      (expand-directory-prefixes
	       (string-components string sub-directory-delimiters)))))
    (lambda (device components)
      (call-with-values (lambda () (parse-name (car (last-pair components))))
	(lambda (name type)
	  (dos/make-pathname
	   host
	   device
	   (parse-directory (except-last-pair components) device)
	   name
	   type
	   'unspecific))))))

;;; COMPONENTS are the directory's parts, split at the separators.  An
;;; empty first part makes it absolute.  Without a drive, a second empty
;;; part means a UNC path, \\server\share\...: the directory keeps an
;;; empty component before "server", which the printer turns back into
;;; the two separators.  Other empty parts, from doubled separators, are
;;; dropped, as on Unix.
(define (parse-directory components device)
  (and (pair? components)
       (simplify-directory
	(if (fix:= 0 (string-length (car components)))
	    (cons 'absolute
		  (if (and (not device)
			   (pair? (cdr components))
			   (fix:= 0 (string-length (cadr components))))
		      (cons "" (parse-directory-components (cddr components)))
		      (parse-directory-components (cdr components))))
	    (cons 'relative (parse-directory-components components))))))

(define (expand-directory-prefixes components)
  (let ((string (car components))
	(replace-head
	 (lambda (string)
	   ;; If STRING has a trailing slash, and it's followed by a
	   ;; slash, drop the trailing slash to avoid doubling.
	   (let ((head (string-components string sub-directory-delimiters)))
	     (append (if (and (pair? (cdr components))
			      (pair? (cdr head))
			      (fix:= 0 (string-length (car (last-pair head)))))
			 (except-last-pair head)
			 head)
		     (cdr components))))))
    (let ((end (string-length string)))
      (if (or (fix:= 0 end)
	      (not (*expand-directory-prefixes?*)))
	  components
	  (case (string-ref string 0)
	    ((#\$)
	     (if (fix:= 1 end)
		 components
		 (let ((value
			(get-environment-variable (substring string 1 end))))
		   (if (not value)
		       components
		       (replace-head value)))))
	    ((#\~)
	     (let ((expansion
		    (ignore-errors
		     (lambda ()
		       (if (= 1 end)
			   (current-home-directory)
			   (user-home-directory (substring string 1 end)))))))
	       (if (condition? expansion)
		   components
		   (replace-head (->namestring expansion)))))
	    (else components))))))

(define (parse-device-and-path components)
  (let ((string (car components)))
    (if (and (fix:= 2 (string-length string))
	     (char=? #\: (string-ref string 1))
	     (char-alphabetic? (string-ref string 0)))
	(values (string->immutable (ascii-upcase (string-head string 1)))
		(cons "" (cdr components)))
	(values #f components))))

(define (simplify-directory directory)
  (cond ((and (eq? (car directory) 'relative) (null? (cdr directory))) #f)
	((equal? '(absolute up) directory) '(absolute))
	(else directory)))

(define (parse-directory-components components)
  (map parse-directory-component
       (remove (lambda (component)
		 (fix:= 0 (string-length component)))
	       components)))

(define (parse-directory-component component)
  (cond ((string=? ".." component) 'up)
	((string=? "." component) 'here)
	(else component)))

(define (string-components string delimiters)
  (substring-components string 0 (string-length string) delimiters))

(define (substring-components string start end delimiters)
  (let loop ((start start))
    (let ((index (string-find-next-char-in-set string delimiters start end)))
      (if index
	  (cons (substring string start index) (loop (fix:+ index 1)))
	  (list (substring string start end))))))

(define (parse-name string)
  (let ((dot (string-find-previous-char string #\.))
	(end (string-length string)))
    (if (or (not dot)
	    (fix:= dot 0)
	    (fix:= dot (fix:- end 1))
	    (char=? #\. (string-ref string (fix:- dot 1))))
	(values (cond ((fix:= end 0) #f)
		      ((string=? "*" string) 'wild)
		      (else string))
		#f)
	(values (extract string 0 dot)
		(extract string (fix:+ dot 1) end)))))

(define (extract string start end)
  (if (and (fix:= 1 (fix:- end start))
	   (char=? #\* (string-ref string start)))
      'wild
      (substring string start end)))

;;;; Pathname printer

(define (dos/pathname->namestring pathname)
  (string-append (print-device (%pathname-device pathname))
		 (print-directory (%pathname-directory pathname))
		 (print-name (%pathname-name pathname)
			     (%pathname-type pathname))))

(define (print-device device)
  (if (or (not device) (eq? device 'unspecific))
      ""
      (string-append device ":")))

(define (print-directory directory)
  (cond ((or (not directory) (eq? directory 'unspecific))
	 "")
	((pair? directory)
	 (string-append
	  (if (eq? (car directory) 'absolute)
              sub-directory-delimiter-string
              "")
	  (let loop ((directory (cdr directory)))
	    (if (null? directory)
		""
		(string-append (print-directory-component (car directory))
			       sub-directory-delimiter-string
			       (loop (cdr directory)))))))
	(else
	 (error:illegal-pathname-component directory "directory"))))

(define (print-directory-component component)
  (cond ((eq? component 'up) "..")
	((eq? component 'here) ".")
	((string? component) component)
	(else
	 (error:illegal-pathname-component component "directory component"))))

(define (print-name name type)
  (let ((name (or (print-component name) ""))
	(type (print-component type)))
    (if type
	(string-append name "." type)
	name)))

(define (print-component component)
  (cond ((or (not component) (string? component)) component)
	((eq? component 'wild) "*")
	(else (error:illegal-pathname-component component "component"))))

;;;; Pathname Constructors

(define (dos/make-pathname host device directory name type version)
  (%%make-pathname
   host
   (cond ((string? device) device)
	 ((memq device '(#f unspecific)) device)
	 (else (error:illegal-pathname-component device "device")))
   (cond ((or (not directory) (eq? directory 'unspecific))
	  directory)
	 ((and (list? directory)
	       (not (null? directory))
	       (memq (car directory) '(relative absolute))
	       (every (lambda (element)
			(if (string? element)
			    (not (fix:= 0 (string-length element)))
			    (memq element '(up here))))
		      (if (server-directory? directory)
			  (cddr directory)
			  (cdr directory))))
	  (simplify-directory directory))
	 (else
	  (error:illegal-pathname-component directory "directory")))
   (if (or (memq name '(#f wild))
	   (and (string? name) (not (fix:= 0 (string-length name)))))
       name
       (error:illegal-pathname-component name "name"))
   (if (or (memq type '(#f wild))
	   (and (string? type) (not (fix:= 0 (string-length type)))))
       type
       (error:illegal-pathname-component type "type"))
   (if (memq version '(#f unspecific wild newest))
       'unspecific
       (error:illegal-pathname-component version "version"))))

(define (%%make-pathname host device directory name type version)
  ;; This is a kludge to make the \\foo\bar notation work correctly.
  ;; This kludge does not distinguish the \\foo component from any
  ;; other directory component, as some rare programs might wish,
  ;; because doing so is a more pervasive change.  Until someone has
  ;; the energy to fix it correctly, this will have to do.
  (%make-pathname host
		  (if (server-directory? directory) 'unspecific device)
		  directory
		  name
		  type
		  version))

(define (server-directory? directory)
  (and (pair? directory)
       (eq? (car directory) 'absolute)
       (pair? (cdr directory))
       (string? (cadr directory))
       (fix:= 0 (string-length (cadr directory)))))

(define (dos/directory-pathname? pathname)
  (and (not (%pathname-name pathname))
       (not (%pathname-type pathname))))

(define (dos/directory-pathname pathname)
  (%%make-pathname (%pathname-host pathname)
		   (%pathname-device pathname)
		   (%pathname-directory pathname)
		   #f
		   #f
		   'unspecific))

(define (dos/file-pathname pathname)
  (%%make-pathname (%pathname-host pathname)
		   #f
		   #f
		   (%pathname-name pathname)
		   (%pathname-type pathname)
		   (%pathname-version pathname)))

(define (dos/pathname-as-directory pathname)
  (let ((name (%pathname-name pathname))
	(type (%pathname-type pathname)))
    (if (or name type)
	(%%make-pathname
	 (%pathname-host pathname)
	 (%pathname-device pathname)
	 (simplify-directory
	  (let ((directory (%pathname-directory pathname))
		(component
		 (parse-directory-component (print-name name type))))
	    (cond ((not (pair? directory)) (list 'relative component))
		  ((equal? component ".") directory)
		  (else (append directory (list component))))))
	 #f
	 #f
	 'unspecific)
	pathname)))

(define (dos/directory-pathname-as-file pathname)
  (let ((directory (%pathname-directory pathname)))
    (if (not (and (pair? directory)
		  (or (eq? 'absolute (car directory))
		      (pair? (cdr directory)))))
	(error:bad-range-argument pathname 'directory-pathname-as-file))
    (if (or (%pathname-name pathname)
	    (%pathname-type pathname)
	    (null? (cdr directory)))
	pathname
	(call-with-values
	    (lambda ()
	      (parse-name
	       (print-directory-component (car (last-pair directory)))))
	  (lambda (name type)
	    (%%make-pathname (%pathname-host pathname)
			     (%pathname-device pathname)
			     (simplify-directory (except-last-pair directory))
			     name
			     type
			     'unspecific))))))

;;;; Miscellaneous

(define (dos/pathname-wild? pathname)
  (let ((namestring (file-namestring pathname)))
    (or (string-find-next-char namestring #\*)
	(string-find-next-char namestring #\?))))

(define (dos/pathname->truename pathname)
  (if (file-exists-direct? pathname)
      pathname
      (dos/pathname->truename
       (error:file-operation 0 "find" "file" "file does not exist"
			     dos/pathname->truename (list pathname)))))

(define (dos/user-homedir-pathname host)
  (and (eq? host local-host)
       (pathname-as-directory (current-home-directory))))

(define (dos/init-file-pathname host)
  (let ((pathname
	 (merge-pathnames init-file-name (dos/user-homedir-pathname host))))
    (and (file-exists? pathname)
	 pathname)))

(define (dos/pathname-simplify pathname)
  (let ((pathname (delete-here pathname)))
    (let ((directory (pathname-directory pathname)))
      (or (and (pair? directory)
	     (let ((directory*
		    (cons (car directory)
			  (reverse!
			   (let loop ((elements (reverse (cdr directory))))
			     (if (null? elements)
				 '()
				 (let ((head (car elements))
				       (tail (loop (cdr elements))))
				   (if (and (eq? head 'up)
					    (not (null? tail))
					    (not (eq? (car tail) 'up)))
				       (cdr tail)
				       (cons head tail)))))))))
	       (and (not (equal? directory directory*))
		    (let ((pathname*
			   (pathname-new-directory pathname directory*)))
		      (and ((ucode-primitive file-eq? 2)
			    (string-for-primitive (->namestring pathname))
			    (string-for-primitive (->namestring pathname*)))
			   pathname*)))))
	  pathname))))

;;; "." does nothing in a directory, so it can always go.
(define (delete-here pathname)
  (let ((directory (pathname-directory pathname)))
    (if (and (pair? directory) (memq 'here (cdr directory)))
	(pathname-new-directory pathname
				(cons (car directory)
				      (delete 'here (cdr directory))))
	pathname)))

;;;; Comparing names

;;; Windows port: Windows takes two file names as the same if they are
;;; when each UTF-16 unit is upper-cased by the file system's table,
;;; which leaves alone some letters that Unicode's upper case changes
;;; (NT-FILE-NAME-UPCASE in prntfs.c).  So do pathname=?, pathname-hash,
;;; file-name=? and the like (pathname.scm), through these: ASCII here,
;;; other letters by Windows.

(define-integrable (ascii-upcase-code n)
  (if (and (fix:<= #x61 n) (fix:<= n #x7A))
      (fix:- n #x20)
      n))

(define (dos/file-name=? x y)
  (let ((end (string-length x)))
    (and (fix:= end (string-length y))
	 (let loop ((i 0))
	   (or (fix:= i end)
	       (let ((a (char->integer (string-ref x i)))
		     (b (char->integer (string-ref y i))))
		 (cond ((fix:= a b)
			(loop (fix:+ i 1)))
		       ((or (fix:>= a #x80) (fix:>= b #x80))
			(string=? (dos/file-name-key x) (dos/file-name-key y)))
		       ((fix:= (ascii-upcase-code a) (ascii-upcase-code b))
			(loop (fix:+ i 1)))
		       (else #f))))))))

;;; The same string for names that dos/file-name=? takes as the same.
(define (dos/file-name-key string)
  (if (ascii? string)
      (ascii-upcase string)
      (string-from-primitive
       ((ucode-primitive nt-file-name-upcase 1)
	(string-for-primitive string)))))

(define (ascii? string)
  (let ((end (string-length string)))
    (let loop ((i 0))
      (or (fix:= i end)
	  (and (fix:< (char->integer (string-ref string i)) #x80)
	       (loop (fix:+ i 1)))))))

;;; STRING with its ASCII letters in capitals: itself if it has no small
;;; ones, else a copy.
(define (ascii-upcase string)
  (let ((end (string-length string)))
    (let loop ((i 0))
      (cond ((fix:= i end)
	     string)
	    ((let ((n (char->integer (string-ref string i))))
	       (fix:= n (ascii-upcase-code n)))
	     (loop (fix:+ i 1)))
	    (else
	     (let ((copy (string-copy string)))
	       (do ((i i (fix:+ i 1)))
		   ((fix:= i end))
		 (let ((n (char->integer (string-ref copy i))))
		   (string-set! copy i (integer->char (ascii-upcase-code n)))))
	       copy))))))
