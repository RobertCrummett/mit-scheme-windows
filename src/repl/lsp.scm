;;;; A language server: mit-scheme --lsp, mechanics --lsp
;;;
;;; The Language Server Protocol over standard input and output: JSON-RPC
;;; 2.0 messages, each after a Content-Length header counting its UTF-8
;;; bytes.  The editor's text is analysed by ide-check.scm, never run; the
;;; environment's names (scmutils' in mechanics) and their arities,
;;; parameters and sources come from ide.scm's API.
;;;
;;; Served: initialize, shutdown, exit, $/cancelRequest; text sync, whole
;;; or incremental; diagnostics, published once typing stops for a moment;
;;; completion (and its resolve), hover, signatureHelp, definition,
;;; references, documentHighlight, rename (and prepareRename),
;;; documentSymbol, formatting and rangeFormatting (the indentation of the
;;; REPL's line editor, line-edit.scm).
;;;
;;; Messages are handled one at a time, in order.  Those that have arrived
;;; are read before any is handled, so a request cancelled while it waits
;;; is answered at once as cancelled.  MITSCHEME_LSP_LOG names a file that
;;; gets a line for each message and whatever Scheme wrote meanwhile.
;;;
;;; The macOS port has this file too: what differs, how a path is written,
;;; is in the last part.

(declare (usual-integrations))

;;;; JSON

;;; An object is an alist with strings for keys, '() the empty object; an
;;; array a vector; null the symbol null; true and false #t and #f.  (Not
;;; symbols for keys: the band's reader folds the case of those written
;;; here.)

(define (json-ref object . keys)	;#f where there is nothing
  (let loop ((object object) (keys keys))
    (cond ((null? keys) object)
	  ((and (pair? object) (pair? (car object)) (assoc (car keys) object))
	   => (lambda (entry) (loop (cdr entry) (cdr keys))))
	  (else #f))))

(define (json-read-string text)
  (let ((n (string-length text))
	(i 0))
    (define (fail)
      (error "Bad JSON at" i))
    (define (skip!)
      (if (and (< i n) (memv (string-ref text i) '(#\space #\tab #\newline #\return)))
	  (begin (set! i (+ i 1)) (skip!))))
    (define (expect! c)
      (skip!)
      (if (and (< i n) (char=? (string-ref text i) c))
	  (set! i (+ i 1))
	  (fail)))
    (define (value)
      (skip!)
      (if (>= i n) (fail))
      (let ((c (string-ref text i)))
	(cond ((char=? c #\{) (set! i (+ i 1)) (members))
	      ((char=? c #\[) (set! i (+ i 1)) (elements))
	      ((char=? c #\") (set! i (+ i 1)) (string-value))
	      ((word? "true") #t)
	      ((word? "false") #f)
	      ((word? "null") 'null)
	      (else (number-value)))))
    (define (word? word)
      (let ((end (+ i (string-length word))))
	(and (<= end n)
	     (string=? (substring text i end) word)
	     (begin (set! i end) #t))))
    (define (members)
      (skip!)
      (if (and (< i n) (char=? (string-ref text i) #\}))
	  (begin (set! i (+ i 1)) '())
	  (let loop ((entries '()))
	    (skip!)
	    (expect! #\")
	    (let ((key (string-value)))
	      (expect! #\:)
	      (let ((entries (cons (cons key (value)) entries)))
		(skip!)
		(cond ((and (< i n) (char=? (string-ref text i) #\,))
		       (set! i (+ i 1))
		       (loop entries))
		      (else (expect! #\}) (reverse! entries))))))))
    (define (elements)
      (skip!)
      (if (and (< i n) (char=? (string-ref text i) #\]))
	  (begin (set! i (+ i 1)) (vector))
	  (let loop ((items '()))
	    (let ((items (cons (value) items)))
	      (skip!)
	      (cond ((and (< i n) (char=? (string-ref text i) #\,))
		     (set! i (+ i 1))
		     (loop items))
		    (else (expect! #\]) (list->vector (reverse! items))))))))
    (define (string-value)
      (let ((port (open-output-string)))
	(let loop ()
	  (if (>= i n) (fail))
	  (let ((c (string-ref text i)))
	    (set! i (+ i 1))
	    (cond ((char=? c #\") (get-output-string port))
		  ((char=? c #\\)
		   (if (>= i n) (fail))
		   (let ((e (string-ref text i)))
		     (set! i (+ i 1))
		     (case e
		       ((#\n) (write-char #\newline port))
		       ((#\t) (write-char #\tab port))
		       ((#\r) (write-char #\return port))
		       ((#\b) (write-char #\backspace port))
		       ((#\f) (write-char #\page port))
		       ((#\u) (write-char (unicode-escape) port))
		       (else (write-char e port))))
		   (loop))
		  (else (write-char c port) (loop)))))))
    (define (hex4)
      (if (> (+ i 4) n) (fail))
      (let ((value (string->number (substring text i (+ i 4)) 16)))
	(if (not value) (fail))
	(set! i (+ i 4))
	value))
    (define (unicode-escape)
      (let ((code (hex4)))
	(if (and (<= #xD800 code #xDBFF)
		 (<= (+ i 6) n)
		 (char=? (string-ref text i) #\\)
		 (char=? (string-ref text (+ i 1)) #\u))
	    (begin
	      (set! i (+ i 2))
	      (let ((low (hex4)))
		(integer->char (+ #x10000
				  (* (- code #xD800) #x400)
				  (- low #xDC00)))))
	    (if (<= #xD800 code #xDFFF)
		#\xFFFD
		(integer->char code)))))
    (define (number-value)
      (let ((start i))
	(let loop ()
	  (if (and (< i n) (memv (string-ref text i)
				 '(#\- #\+ #\. #\e #\E #\0 #\1 #\2 #\3 #\4
				   #\5 #\6 #\7 #\8 #\9)))
	      (begin (set! i (+ i 1)) (loop))))
	(or (and (> i start) (string->number (substring text start i)))
	    (fail))))
    (let ((result (value)))
      (skip!)
      (if (< i n) (fail))
      result)))

(define (json->string object)
  (let ((out (string-builder)))
    (json-write object out)
    (out)))

;;; OUT is a string builder.
(define (json-write object out)
  (cond ((eq? object #t) (out "true"))
	((eq? object #f) (out "false"))
	((eq? object 'null) (out "null"))
	((string? object) (json-write-string object out))
	((symbol? object) (json-write-string (symbol->string object) out))
	((exact-integer? object) (out (number->string object)))
	((real? object)
	 (let ((s (number->string (exact->inexact object))))
	   (out (cond ((string-suffix? "." s) (string-append s "0"))
		      ((string-prefix? "." s) (string-append "0" s))
		      ((string-prefix? "-." s) (string-append "-0" (string-tail s 1)))
		      (else s)))))
	((vector? object)
	 (out #\[)
	 (let ((n (vector-length object)))
	   (do ((k 0 (+ k 1)))
	       ((= k n))
	     (if (> k 0) (out #\,))
	     (json-write (vector-ref object k) out)))
	 (out #\]))
	((list? object)
	 (out #\{)
	 (let loop ((entries object) (first? #t))
	   (if (pair? entries)
	       (begin
		 (if (not first?) (out #\,))
		 (json-write-string (caar entries) out)
		 (out #\:)
		 (json-write (cdar entries) out)
		 (loop (cdr entries) #f))))
	 (out #\}))
	(else (json-write-string (write-to-string object) out))))

(define (json-write-string string out)
  (out #\")
  (let ((n (string-length string)))
    (let loop ((start 0) (i 0))
      (if (< i n)
	  (let* ((c (string-ref string i))
		 (escape
		  (case c
		    ((#\") "\\\"")
		    ((#\\) "\\\\")
		    ((#\newline) "\\n")
		    ((#\return) "\\r")
		    ((#\tab) "\\t")
		    (else
		     (and (< (char->integer c) #x20)
			  (string-append "\\u"
					 (string-pad-left
					  (number->string (char->integer c) 16) 4 #\0)))))))
	    (if escape
		(begin
		  (if (< start i) (out (substring string start i)))
		  (out escape)
		  (loop (+ i 1) (+ i 1)))
		(loop start (+ i 1))))
	  (out (if (= start 0) string (substring string start n))))))
  (out #\"))

;;;; Messages on the standard channels

(define primitive-io (->environment '(runtime primitive-io)))
(define tty-input-channel (access tty-input-channel primitive-io))
(define tty-output-channel (access tty-output-channel primitive-io))
(define channel-read (access channel-read primitive-io))
(define channel-write-block (access channel-write-block primitive-io))
(define test-for-io-on-channel (access test-for-io-on-channel primitive-io))
(define register-timer-event (access register-timer-event (->environment '(runtime thread))))
(define deregister-timer-event (access deregister-time-event (->environment '(runtime thread))))

(define input-buffer (make-bytevector 65536))
(define input-start 0)
(define input-end 0)

(define (fill-input!)			;#f at the end of the input
  (let ((n (channel-read (tty-input-channel) input-buffer 0
			 (bytevector-length input-buffer))))
    (set! input-start 0)
    (set! input-end (or n 0))
    (and n (> n 0))))

(define (input-waiting?)
  (or (< input-start input-end)
      (eq? 'read (test-for-io-on-channel (tty-input-channel) 'read #f))))

;;; Wait until there is input or MS milliseconds have passed (or a little
;;; more: the timer is coarse), whichever is first.
(define (wait-for-input ms)
  (if (not (input-waiting?))
      (let* ((done? #f)
	     (timer (register-timer-event (max ms 1) (lambda () (set! done? #t)))))
	(test-for-io-on-channel (tty-input-channel) 'read #t)
	(if (not done?) (deregister-timer-event timer)))))

(define (read-input-byte)		;or #f at the end
  (and (or (< input-start input-end) (fill-input!))
       (let ((byte (bytevector-u8-ref input-buffer input-start)))
	 (set! input-start (+ input-start 1))
	 byte)))

(define (read-input-bytes n)		;or #f at the end
  (let ((bytes (make-bytevector n)))
    (let loop ((k 0))
      (cond ((= k n) bytes)
	    ((or (< input-start input-end) (fill-input!))
	     (let ((m (min (- n k) (- input-end input-start))))
	       (bytevector-copy! bytes k input-buffer input-start (+ input-start m))
	       (set! input-start (+ input-start m))
	       (loop (+ k m))))
	    (else #f)))))

(define (read-header-line)		;without its CR LF, or #f at the end
  (let ((port (open-output-string)))
    (let loop ()
      (let ((byte (read-input-byte)))
	(cond ((not byte) #f)
	      ((= byte 10)
	       (let ((line (get-output-string port)))
		 (if (string-suffix? "\r" line)
		     (string-head line (- (string-length line) 1))
		     line)))
	      (else (write-char (integer->char byte) port) (loop)))))))

;;; The next message, parsed, or eof at the end of the input.  A message
;;; that is not JSON is (bad . reason).
(define (read-message)
  (let loop ((length #f))
    (let ((line (read-header-line)))
      (cond ((not line) (eof-object))
	    ((string-null? line)
	     (if length
		 (let ((bytes (read-input-bytes length)))
		   (if bytes
		       (call-with-current-continuation
			 (lambda (k)
			   (with-exception-handler
			       (lambda (condition)
				 (k (cons 'bad (if (condition? condition)
						   (condition/report-string condition)
						   "bad message"))))
			     (lambda ()
			       (json-read-string (utf8->string bytes))))))
		       (eof-object)))
		 (loop #f)))
	    ((string-prefix-ci? "content-length:" line)
	     (loop (string->number (string-trim (string-tail line 15)))))
	    (else (loop length))))))

(define (send-message message)
  (let* ((body (string->utf8 (json->string message)))
	 (header (string->utf8
		  (string-append "Content-Length: "
				 (number->string (bytevector-length body))
				 "\r\n\r\n"))))
    (log-line "->" (bytevector-length body) (or (json-ref message "method")
						(json-ref message "id")))
    (channel-write-block (tty-output-channel) header 0 (bytevector-length header))
    (channel-write-block (tty-output-channel) body 0 (bytevector-length body))))

(define (send-result id result)
  (send-message `(("jsonrpc" . "2.0") ("id" . ,id) ("result" . ,result))))

(define (send-error id code message)
  (send-message `(("jsonrpc" . "2.0") ("id" . ,id)
		  ("error" . (("code" . ,code) ("message" . ,message))))))

(define (send-notification method params)
  (send-message `(("jsonrpc" . "2.0") ("method" . ,method) ("params" . ,params))))

(define log-file #f)

(define (log-line . items)
  (if log-file
      (call-with-current-continuation
	(lambda (k)
	  (with-exception-handler
	      (lambda (condition) condition (k #f))
	    (lambda ()
	      (call-with-append-file log-file
		(lambda (port)
		  (for-each (lambda (item) (display item port) (write-char #\space port))
			    items)
		  (newline port)))))))))

;;;; Documents

(define-record-type document
    (make-document uri text version check checked deadline)
    document?
  (uri document-uri)
  (text document-text set-document-text!)
  (version document-version set-document-version!)
  (check document-check* set-document-check!) ;the last analysis
  (checked document-checked set-document-checked!) ;the version it is of
  (deadline document-deadline set-document-deadline!)) ;for diagnostics, or #f

(define documents '())			;((uri . document) ...)

(define (find-document uri)
  (let ((entry (assoc uri documents)))
    (and entry (cdr entry))))

;;; The analysis of DOCUMENT's text as it is now.
(define (document-check document)
  (if (not (and (document-check* document)
		(eqv? (document-checked document) (document-version document))))
      (begin
	(set-document-check! document
			     (check-text (document-text document)
					 environment
					 (document-loader document)))
	(set-document-checked! document (document-version document))))
  (document-check* document))

(define environment #f)			;where the editor's code is meant to run
(define position-encoding "utf-16")
(define shut-down? #f)
(define debounce-ms 150)

;;; (load "file") in a document: the definitions of FILE, relative to the
;;; document's folder, or #f if it cannot be read.
(define (document-loader document)
  (let ((path (uri->path (document-uri document))))
    (lambda (name)
      (and path
	   (let ((file (find file-regular?
			     (let ((name (if (absolute-path? name)
					     name
					     (string-append (path-directory path) name))))
			       (list name (string-append name ".scm"))))))
	     (and file (loaded-definitions file)))))))

(define loaded-files (make-equal-hash-table)) ;path -> (time . definitions)

(define (loaded-definitions path)
  (let ((time (file-modification-time path))
	(known (hash-table-ref/default loaded-files path #f)))
    (if (and known (eqv? (car known) time))
	(cdr known)
	(let* ((text (read-file-text path))
	       (definitions
		 (and text
		      (let ((parsed (parse-text text)))
			(map (lambda (definition)
			       (let ((node (car definition))
				     (position (offset->position parsed (node-start (car definition)))))
				 (list (node-datum node) (cadr definition) path
				       (car position) (cdr position)
				       (definition-arity node (caddr definition)))))
			     (file-definitions parsed))))))
	  (hash-table-set! loaded-files path (cons time definitions))
	  definitions))))

(define (read-file-text path)		;UTF-8, else Latin-1; or #f
  (call-with-current-continuation
    (lambda (k)
      (with-exception-handler
	  (lambda (condition) condition (k #f))
	(lambda ()
	  (let ((bytes (call-with-port (open-binary-input-file path)
			 (lambda (port)
			   (let ((bytes (read-bytevector (file-length path) port)))
			     (if (eof-object? bytes) (bytevector) bytes))))))
	    (call-with-current-continuation
	      (lambda (k2)
		(with-exception-handler
		    (lambda (condition) condition (k2 (iso8859-1->string bytes)))
		  (lambda () (utf8->string bytes)))))))))))

;;; Apply a didChange's change: a range and its new text, or a whole text.
(define (apply-change text change)
  (let ((range (json-ref change "range"))
	(new (or (json-ref change "text") "")))
    (if (and range (pair? range))
	(let ((start (position->index text (json-ref range "start")))
	      (end (position->index text (json-ref range "end"))))
	  (string-append (string-head text start) new (string-tail text (max start end))))
	new)))

;;;; Positions

;;; LSP's (line, character): character in UTF-16 code units, unless the
;;; client takes UTF-32, which is Scheme's characters.

(define (line-start-index text line)	;of LINE, or the end
  (let loop ((i 0) (line line))
    (if (= line 0)
	i
	(let ((nl (string-search-forward "\n" text i)))
	  (if nl (loop (+ nl 1) (- line 1)) (string-length text))))))

(define (line-end-index text start)	;before its CR LF or LF
  (let* ((nl (string-search-forward "\n" text start))
	 (end (or nl (string-length text))))
    (if (and (> end start) (char=? (string-ref text (- end 1)) #\return))
	(- end 1)
	end)))

(define (position->index text position)
  (let* ((start (line-start-index text (or (json-ref position "line") 0)))
	 (end (line-end-index text start)))
    (let loop ((i start) (units (or (json-ref position "character") 0)))
      (if (or (>= i end) (<= units 0))
	  i
	  (loop (+ i 1) (- units (char-units (string-ref text i))))))))

(define (char-units c)
  (if (and (string=? position-encoding "utf-16") (> (char->integer c) #xFFFF)) 2 1))

;;; The LSP position of an offset into CHECK's text.
(define (check-lsp-position check offset)
  (let* ((position (check-position check offset))
	 (text (check-text-string check))
	 (start (- offset (cdr position))))
    `(("line" . ,(car position))
      ("character" . ,(units-between text start offset)))))

(define (units-between text start end)
  (if (string=? position-encoding "utf-16")
      (let loop ((i start) (units 0))
	(if (< i end)
	    (loop (+ i 1) (+ units (char-units (string-ref text i))))
	    units))
      (- end start)))

(define (check-range check start end)
  `(("start" . ,(check-lsp-position check start))
    ("end" . ,(check-lsp-position check end))))

(define (node-range check node)
  (check-range check (node-start node) (node-end node)))

(define (lsp-offset check position)
  (position->index (check-text-string check) position))

;;;; The loop

(define queue '())			;messages read, not handled yet

(define (lsp-serve #!optional env)
  (set! environment
	(if (default-object? env) (nearest-repl/environment) env))
  (set! log-file (let ((v (get-environment-variable "MITSCHEME_LSP_LOG")))
		   (and v (not (string-null? v)) v)))
  (log-line "start" (program-name))
  (let loop ()
    (let ((message (next-message)))
      (if (eof-object? message)
	  (lsp-exit (if shut-down? 0 1))
	  (begin
	    (handle-quietly message)
	    (loop))))))

;;; The next message to handle.  While diagnostics are due, wait for a
;;; message only until they are; then publish them.
(define (next-message)
  (let loop ()
    (read-waiting!)
    (cond ((pair? queue)
	   (let ((message (car queue)))
	     (set! queue (cdr queue))
	     message))
	  ((earliest-deadline)
	   => (lambda (deadline)
		(let ((now (real-time-clock)))
		  (if (>= now deadline)
		      (publish-due-diagnostics!)
		      (wait-for-input (- deadline now))))
		(loop)))
	  ((eq? warm 'due)
	   (warm-up!)
	   (loop))
	  (else
	   (let ((message (read-message)))
	     (if (eof-object? message)
		 message
		 (begin (enqueue! message) (loop))))))))

(define (read-waiting!)
  (if (input-waiting?)
      (let ((message (read-message)))
	(if (eof-object? message)
	    (set! queue (append queue (list message)))
	    (begin
	      (enqueue! message)
	      (read-waiting!))))))

;;; A cancelled request still waiting is answered at once.
(define (enqueue! message)
  (if (and (pair? message) (equal? (json-ref message "method") "$/cancelRequest"))
      (let* ((id (json-ref message "params" "id"))
	     (waiting (find (lambda (m)
			      (and (pair? m) (equal? (json-ref m "id") id) (json-ref m "method")))
			    queue)))
	(if waiting
	    (begin
	      (set! queue (delete waiting queue))
	      (send-error id -32800 "cancelled"))))
      (set! queue (append queue (list message)))))

(define (lsp-exit code)
  (log-line "exit" code)
  (%exit code))

;;; Handle MESSAGE, with whatever Scheme writes kept off the channel, and
;;; with any error, or an abort (as when the stack overflows), answered.
(define (handle-quietly message)
  (let ((output (open-output-string))
	(id (and (pair? message) (json-ref message "id")))
	(method (and (pair? message) (json-ref message "method"))))
    (log-line "<-" (or method "reply") (or id ""))
    (let ((failure
	   (call-with-current-continuation
	     (lambda (k)
	       (with-restart 'abort "Back to the language server."
		   (lambda (#!optional message) (k (if (string? message) message "aborted")))
		   values
		 (lambda ()
		   (with-exception-handler
		       (lambda (condition)
			 (k (if (condition? condition)
				(condition/report-string condition)
				"error")))
		     (lambda ()
		       (parameterize ((current-output-port output)
				      (notification-output-port output)
				      (trace-output-port output)
				      (param:suppress-loading-message? #t))
			 (handle message))
		       #f))))))))
      (let ((written (get-output-string output)))
	(if (not (string-null? written)) (log-line "output:" written)))
      (if failure
	  (begin
	    (log-line "failed:" failure)
	    (if (and id method)
		(send-error id -32603 failure)))))))

(define (handle message)
  (cond ((and (pair? message) (eq? (car message) 'bad))
	 (send-error 'null -32700 (cdr message)))
	((not (pair? message)) unspecific)
	(else
	 (let ((method (json-ref message "method"))
	       (id (json-ref message "id"))
	       (params (or (json-ref message "params") '())))
	   (cond ((not method) unspecific)	;a reply to us
		 ((assoc method request-handlers)
		  => (lambda (entry)
		       (cond ((not id) unspecific)
			     ((and (not environment-ready?)
				   (not (string=? method "initialize")))
			      (send-error id -32002 "not initialized"))
			     (else (send-result id ((cdr entry) params))))))
		 ((assoc method notification-handlers)
		  => (lambda (entry) ((cdr entry) params)))
		 (id (send-error id -32601 (string-append "no method " method)))
		 (else unspecific))))))

(define environment-ready? #f)

;;;; Diagnostics

(define (earliest-deadline)
  (fold (lambda (entry earliest)
	  (let ((deadline (document-deadline (cdr entry))))
	    (if (and deadline (or (not earliest) (< deadline earliest)))
		deadline
		earliest)))
	#f
	documents))

(define (publish-due-diagnostics!)
  (let ((now (real-time-clock)))
    (for-each (lambda (entry)
		(let ((document (cdr entry)))
		  (if (and (document-deadline document)
			   (<= (document-deadline document) now))
		      (begin
			(set-document-deadline! document #f)
			(handle-quietly `(("method" . "$/publish")
					  ("params" . (("uri" . ,(document-uri document))))))))))
	      documents)))

(define (publish-diagnostics! document)
  (let ((check (document-check document)))
    (send-notification
     "textDocument/publishDiagnostics"
     `(("uri" . ,(document-uri document))
       ("version" . ,(document-version document))
       ("diagnostics"
	. ,(list->vector
	    (map (lambda (diagnostic)
		   `(("range" . ,(check-range check (car diagnostic) (cadr diagnostic)))
		     ("severity" . ,(case (caddr diagnostic)
				    ((error) 1) ((warning) 2) ((hint) 4) (else 3)))
		     ("source" . ,(program-name))
		     ("message" . ,(cadddr diagnostic))))
		 (check-diagnostics check))))))))

;;;; Handlers

(define (initialize params)
  (let ((encodings (json-ref params "capabilities" "general" "positionEncodings")))
    (set! position-encoding
	  (if (and (vector? encodings) (member "utf-32" (vector->list encodings)))
	      "utf-32"
	      "utf-16")))
  (set! environment-ready? #t)
  `(("capabilities"
     . (("positionEncoding" . ,position-encoding)
	("textDocumentSync" . (("openClose" . #t) ("change" . 2)))
	("completionProvider" . (("resolveProvider" . #t)))
	("hoverProvider" . #t)
	("signatureHelpProvider" . (("triggerCharacters" . #(" " "("))
				  ("retriggerCharacters" . #(" " ")"))))
	("definitionProvider" . #t)
	("referencesProvider" . #t)
	("documentHighlightProvider" . #t)
	("documentSymbolProvider" . #t)
	("documentFormattingProvider" . #t)
	("documentRangeFormattingProvider" . #t)
	("renameProvider" . (("prepareProvider" . #t)))))
    ("serverInfo" . (("name" . ,(program-name))
		   ("version" . ,(get-subsystem-version-string "Release"))))))

;;; ide.scm's first search of the library's sources takes a while (0.6
;;; s): done when the server is first idle, not at the first hover.
(define (initialized params)
  params
  (if (eq? warm 'cold) (set! warm 'due)))

(define warm 'cold)			;cold, due or done

(define (warm-up!)
  (set! warm 'done)
  (handle-quietly '(("method" . "$/warm-up"))))

(define (did-save params)
  (note-file! (json-ref params "textDocument" "uri")))

(define (note-file! uri)		;for ide.scm's definitions
  (let ((path (uri->path uri)))
    (if path (ide-note-file! path))))

(define (did-open params)
  (let* ((item (json-ref params "textDocument"))
	 (uri (json-ref item "uri"))
	 (document (make-document uri (or (json-ref item "text") "")
				  (or (json-ref item "version") 0) #f #f
				  (real-time-clock))))
    (set! documents (cons (cons uri document)
			  (del-ass uri documents)))
    (note-file! uri)))

(define (del-ass key alist)
  (remove (lambda (entry) (equal? (car entry) key)) alist))

(define (did-change params)
  (let ((document (find-document (json-ref params "textDocument" "uri"))))
    (if document
	(let ((changes (json-ref params "contentChanges")))
	  (set-document-text! document
			      (fold (lambda (change text) (apply-change text change))
				    (document-text document)
				    (if (vector? changes) (vector->list changes) '())))
	  (set-document-version! document
				 (or (json-ref params "textDocument" "version")
				     (+ 1 (document-version document))))
	  (set-document-deadline! document (+ (real-time-clock) debounce-ms))))))

(define (did-close params)
  (let ((uri (json-ref params "textDocument" "uri")))
    (set! documents (del-ass uri documents))
    (send-notification "textDocument/publishDiagnostics"
		       `(("uri" . ,uri) ("diagnostics" . #())))))

(define (publish params)		;from publish-due-diagnostics!
  (let ((document (find-document (json-ref params "uri"))))
    (if document (publish-diagnostics! document))))

;;; The document, its analysis and the offset that PARAMS name.
(define (at-position params receiver)
  (let ((document (find-document (json-ref params "textDocument" "uri"))))
    (if document
	(let ((check (document-check document)))
	  (receiver document check (lsp-offset check (json-ref params "position"))))
	'null)))

(define (shutdown params)
  params
  (set! shut-down? #t)
  'null)

(define (exit-notification params)
  params
  (lsp-exit (if shut-down? 0 1)))

;;;; Completion

(define (completion params)
  (at-position params
    (lambda (document check offset)
      (let* ((text (check-text-string check))
	     (start (name-start text offset))
	     (prefix (fold-name (substring text start offset))))
	(if (in-code? text offset)
	    (let* ((locals
		    (filter-map (lambda (entry)
				  (and (string-prefix? prefix (symbol->string (car entry)))
				       (completion-item (symbol->string (car entry))
							(binding-item-kind (cdr entry))
							(document-uri document))))
				(scope-bindings-at check offset)))
		   (names (remove (lambda (name)
				    (any (lambda (item) (string=? name (json-ref item "label")))
					 locals))
				  (ide-completions prefix environment)))
		   (limit 300)
		   (shown (list-head names (min limit (length names)))))
	      `(("isIncomplete" . ,(or (> (length names) limit) (string-null? prefix)))
		("items" . ,(list->vector
			   (append locals
				   (map (lambda (name)
					  (completion-item name
							   (global-item-kind (string->symbol name))
							   #f))
					shown))))))
	    '(("isIncomplete" . #f) ("items" . #())))))))

(define (completion-item name kind uri)
  `(("label" . ,name)
    ("kind" . ,kind)
    ("data" . (("name" . ,name) ,@(if uri `(("uri" . ,uri)) '())))))

(define (binding-item-kind binding)
  (case (binding-kind binding)
    ((procedure) 3)
    ((macro) 14)
    ((record) 22)
    (else 6)))

(define (global-item-kind symbol)
  (case (environment-kind environment symbol)
    ((procedure) 3)
    ((macro) 14)
    (else 6)))

(define (completion-resolve item)
  (let* ((name (json-ref item "data" "name"))
	 (documentation (and name (name-documentation name (json-ref item "data" "uri")))))
    (if documentation
	(append item `(("documentation" . (("kind" . "markdown") ("value" . ,documentation)))))
	item)))

(define (fold-name name)
  (if (param:reader-fold-case?) (string-foldcase name) name))

(define (name-char? c)
  (not (or (char-whitespace? c)
	   (memv c '(#\( #\) #\[ #\] #\" #\; #\' #\` #\, #\|)))))

(define (name-start text offset)
  (if (and (> offset 0) (name-char? (string-ref text (- offset 1))))
      (name-start text (- offset 1))
      offset))

(define (in-code? text offset)		;not in a string or comment
  (eq? 'code (car (scan text offset))))

;;;; Hover

(define (hover params)
  (at-position params
    (lambda (document check offset)
      (let ((node (check-symbol-at check offset)))
	(if node
	    (let ((text (node-documentation check node (document-uri document))))
	      (if text
		  `(("contents" . (("kind" . "markdown") ("value" . ,text)))
		    ("range" . ,(node-range check node)))
		  'null))
	    'null)))))

(define (node-documentation check node uri)
  (let ((meaning (check-meaning check node)))
    (cond ((binding? meaning) (binding-documentation check meaning uri))
	  ((eq? meaning 'global)
	   (global-documentation (node-datum node)))
	  (else #f))))

(define (name-documentation name uri)
  (let ((symbol (string->symbol name))
	(document (and uri (find-document uri))))
    (let ((binding (and document
			(let ((check (document-check document)))
			  (hash-table-ref/default (check-top check) symbol #f)))))
      (if binding
	  (binding-documentation (document-check document) binding uri)
	  (global-documentation symbol)))))

;;; ide-documentation's text is the arglist, a sentence, and the comment
;;; and first lines of the definition: code in Markdown's fences, the
;;; sentence as text.
(define (global-documentation symbol)
  (let ((text (ide-documentation symbol environment)))
    (and text
	 (let* ((lines (burst-string (string-trim-right text) #\newline #f))
		(arglist (and (pair? lines) (string-prefix? "(" (car lines))
			      (car lines)))
		(lines (if arglist (cdr lines) lines))
		(code (if (pair? lines)
			  (drop-while (lambda (line) (string-null? (string-trim line)))
				      (cdr lines))
			  '())))
	   (string-append
	    (if arglist (scheme-fence (list arglist)) "")
	    (if (pair? lines) (markdown-text (car lines)) "")
	    (if (pair? code) (string-append "\n" (scheme-fence code)) ""))))))

(define (scheme-fence lines)
  (string-append "```scheme\n"
		 (decorated-string-append "" "\n" "" lines)
		 "\n```\n"))

(define (markdown-text string)		;shown as it is
  (call-with-output-string
    (lambda (port)
      (string-for-each (lambda (c)
			 (if (memv c '(#\\ #\` #\* #\_ #\[ #\] #\< #\> #\#))
			     (write-char #\\ port))
			 (write-char c port))
		       string)
      (newline port))))

;;; A binding of the text: how it is called, where, and how it starts.
(define (binding-documentation check binding uri)
  uri
  (let ((head (binding-header check binding))
	(where (cond ((binding-node binding)
		      (string-append "line "
				     (number->string
				      (+ 1 (car (check-position check (node-start (binding-node binding))))))))
		     ((binding-location binding)
		      => (lambda (location)
			   (string-append (car location) ", line "
					  (number->string (+ 1 (cadr location))))))
		     (else #f)))
	(lines (and (binding-form binding)
		    (first-lines (check-text-string check)
				 (node-start (binding-form binding))
				 (node-end (binding-form binding))
				 8))))
    (string-append
     "```scheme\n" (or head (symbol->string (binding-name binding))) "\n```\n"
     (symbol->string (binding-kind binding))
     (if where (string-append ", " where) "")
     (if lines (string-append "\n```scheme\n" lines "\n```") ""))))

;;; "(name a b)" for a procedure the text defines, or #f.
(define (binding-header check binding)
  (let ((node (binding-node binding))
	(form (binding-form binding))
	(text (check-text-string check)))
    (and node form (list-node? form)
	 (let ((items (node-items form)))
	   (and (pair? items) (pair? (cdr items))
		(let ((target (cadr items)))
		  (cond ((and (list-node? target) (not (eq? target node)))
			 ;; The innermost list whose head is the name.
			 (let loop ((target target))
			   (let ((head (and (pair? (node-items target)) (car (node-items target)))))
			     (cond ((eq? head node)
				    (one-line (substring text (node-start target) (node-end target))))
				   ((list-node? head) (loop head))
				   (else #f)))))
			((and (eq? target node) (pair? (cddr items)) (list-node? (caddr items)))
			 (let ((value (node-items (caddr items))))
			   (and (pair? value)
				(named? (car value) 'lambda)
				(pair? (cdr value))
				(string-append "(" (symbol->string (binding-name binding))
					       (let ((formals (cadr value)))
						 (if (list-node? formals)
						     (let ((s (substring text (node-start formals) (node-end formals))))
						       (if (> (string-length s) 2)
							   (string-append " " (substring s 1 (string-length s)))
							   ")"))
						     (string-append " . "
								    (substring text (node-start formals)
									       (node-end formals))
								    ")")))))))
			(else #f))))))))

(define (one-line string)
  (let loop ((words (burst-string string char-whitespace? #t)))
    (decorated-string-append "" " " "" words)))

(define (first-lines text start end count)
  (let loop ((i start) (count count))
    (let ((nl (string-search-forward "\n" text i)))
      (if (and nl (< nl end) (> count 1))
	  (loop (+ nl 1) (- count 1))
	  (let ((stop (if (and nl (< nl end)) nl end)))
	    (string-append (substring text start stop)
			   (if (< stop end) "\n..." "")))))))

;;;; Signature help

(define (signature-help params)
  (at-position params
    (lambda (document check offset)
      document
      (let ((call (enclosing-call check offset)))
	(if call
	    (let* ((head (car (node-items call)))
		   (label (call-label check head)))
	      (if label
		  (let* ((parameters (label-parameters label))
			 (operands (cdr (node-items call)))
			 (index (count (lambda (operand) (< (node-end operand) offset)) operands)))
		    `(("signatures"
		       . #((("label" . ,label)
			    ("parameters"
			     . ,(list->vector
				 (map (lambda (p)
					`(("label" . #(,(units-between label 0 (car p))
						     ,(units-between label 0 (cdr p))))))
				      (map cdr parameters)))))))
		      ("activeSignature" . 0)
		      ("activeParameter" . ,(active-parameter parameters index))))
		  'null))
	    'null)))))

;;; The innermost list around OFFSET whose head is a name, past its head.
(define (enclosing-call check offset)
  (let loop ((nodes (parsed-forms (check-parsed check))) (found #f))
    (let ((node (find (lambda (node)
			(and (memq (node-kind node) '(list vector quote quasiquote unquote unquote-splicing))
			     (< (node-start node) offset)
			     (or (< offset (node-end node))
				 (and (not (node-closed? node)) (= offset (node-end node))))))
		      nodes)))
      (if node
	  (loop (node-items node)
		(if (and (eq? (node-kind node) 'list)
			 (pair? (node-items node))
			 (symbol-node? (car (node-items node)))
			 (< (node-end (car (node-items node))) offset))
		    node
		    found))
	  found))))

(define (call-label check head)
  (let ((meaning (check-meaning check head)))
    (cond ((binding? meaning)
	   (or (binding-header check meaning)
	       (let ((procedure (fluid-let ((the-check check))
				  (shape-procedure (make-ref-shape meaning)))))
		 (and procedure
		      (string-append (symbol->string (binding-name meaning)) ": takes "
				     (arity-phrase (proc-shape-arity procedure)))))))
	  ((eq? meaning 'global)
	   (ide-arglist (node-datum head) environment))
	  (else #f))))

;;; The parameters in LABEL, "(name a #!optional b . c)":
;;; ((kind start . end) ...), KIND required, optional or rest.
(define (label-parameters label)
  (if (not (string-prefix? "(" label))
      '()
      (let ((n (string-length label)))
	(let loop ((i (let skip ((i 1))	;past the name
			(if (and (< i n) (name-char? (string-ref label i)))
			    (skip (+ i 1))
			    i)))
		   (mode 'required)
		   (found '()))
	  (cond ((>= i n) (reverse! found))
		((not (name-char? (string-ref label i))) (loop (+ i 1) mode found))
		(else
		 (let* ((end (let skip ((j i))
			       (if (and (< j n) (name-char? (string-ref label j)))
				   (skip (+ j 1))
				   j)))
			(word (substring label i end)))
		   (cond ((string=? word "#!optional") (loop end 'optional found))
			 ((or (string=? word "#!rest") (string=? word ".")) (loop end 'rest found))
			 (else (loop end (if (eq? mode 'rest) 'after mode)
				     (cons (cons* mode i end) found)))))))))))

(define (active-parameter parameters index)
  (let ((rest (list-index (lambda (p) (eq? (car p) 'rest)) parameters)))
    (cond ((< index (length parameters))
	   (if (and rest (> index rest)) rest index))
	  (rest rest)
	  (else index))))

;;;; Definitions and references

(define (definition params)
  (at-position params
    (lambda (document check offset)
      (let ((node (check-symbol-at check offset)))
	(if node
	    (let ((meaning (check-meaning check node)))
	      (cond ((binding? meaning)
		     (binding-locations check meaning (document-uri document)))
		    ((eq? meaning 'global)
		     (let ((name (node-datum node)))
		       (or (any (lambda (entry)
				  (let* ((other (cdr entry))
					 (check (document-check other))
					 (binding (hash-table-ref/default (check-top check) name #f)))
				    (and binding (binding-node binding)
					 (binding-locations check binding (car entry)))))
				documents)
			   (list->vector
			    (map file-location
				 (ide-definitions name environment))))))
		    (else 'null)))
	    'null)))))

(define (binding-locations check binding uri)
  (cond ((binding-node binding)
	 (vector `(("uri" . ,uri) ("range" . ,(node-range check (binding-node binding))))))
	((binding-location binding) => (lambda (location) (vector (file-location location))))
	(else #())))

;;; LOCATION is (file line column), the column in characters.
(define (file-location location)
  (let* ((path (car location))
	 (document (find (lambda (entry)
			   (let ((other (uri->path (car entry))))
			     (and other (same-path? other path))))
			 documents))
	 (character
	  (if (or (= (caddr location) 0) (string=? position-encoding "utf-32"))
	      (caddr location)
	      (let ((text (if document (document-text (cdr document)) (ide-source-text path))))
		(if text
		    (let ((start (line-start-index text (cadr location))))
		      (units-between text start
				     (min (+ start (caddr location)) (string-length text))))
		    (caddr location)))))
	 (position `(("line" . ,(cadr location)) ("character" . ,character))))
    `(("uri" . ,(if document (car document) (path->uri path)))
      ("range" . (("start" . ,position) ("end" . ,position))))))

;;; ((uri check node ...) ...): where the name at the position is used.
;;; A local name is looked for in its document; a top-level or global
;;; one in every open document.
(define (occurrences params)
  (at-position params
    (lambda (document check offset)
      (let ((node (check-symbol-at check offset)))
	(and node
	     (let ((meaning (check-meaning check node)))
	       (cond ((and (binding? meaning)
			   (not (eq? meaning (hash-table-ref/default (check-top check)
								     (binding-name meaning) #f))))
		      (list (cons* (document-uri document) check
				   (sort (delete-duplicates (binding-references meaning) eq?)
					 (lambda (a b) (< (node-start a) (node-start b)))))))
		     (meaning
		      (filter-map
		       (lambda (entry)
			 (let* ((check (document-check (cdr entry)))
				(nodes (check-top-references check (node-datum node))))
			   (and (pair? nodes) (cons* (car entry) check nodes))))
		       documents))
		     (else #f))))))))

(define (references params)
  (let ((found (occurrences params)))
    (if (pair? found)
	(list->vector
	 (append-map (lambda (entry)
		       (map (lambda (node)
			      `(("uri" . ,(car entry)) ("range" . ,(node-range (cadr entry) node))))
			    (cddr entry)))
		     found))
	#())))

(define (document-highlight params)
  (let ((uri (json-ref params "textDocument" "uri"))
	(found (occurrences params)))
    (let ((entry (and (pair? found) (assoc uri found))))
      (if entry
	  (list->vector (map (lambda (node) `(("range" . ,(node-range (cadr entry) node))))
			     (cddr entry)))
	  #()))))

;;; Only names that an open document defines can be renamed.
(define (renamable? params)
  (at-position params
    (lambda (document check offset)
      document
      (let ((node (check-symbol-at check offset)))
	(and node
	     (let ((meaning (check-meaning check node)))
	       (or (and (binding? meaning) (binding-node meaning))
		   (and (eq? meaning 'global)
			(any (lambda (entry)
			       (let ((binding (hash-table-ref/default
					       (check-top (document-check (cdr entry)))
					       (node-datum node) #f)))
				 (and binding (binding-node binding))))
			     documents))))
	     node)))))

(define (prepare-rename params)
  (let ((node (renamable? params)))
    (if (and node (not (eq? node 'null)))
	(let ((check (document-check (find-document (json-ref params "textDocument" "uri")))))
	  `(("range" . ,(node-range check node))
	    ("placeholder" . ,(symbol->string (node-datum node)))))
	'null)))

(define (rename params)
  (let ((name (json-ref params "newName")))
    (cond ((not (and (string? name)
		     (> (string-length name) 0)
		     (every name-char? (string->list name))
		     (not (string->number name))))
	   (error "Not a name:" name))
	  ((let ((node (renamable? params))) (or (not node) (eq? node 'null)))
	   (error "Only names defined in the open files can be renamed"))
	  (else
	   `(("changes"
	      . ,(map (lambda (entry)
			(cons (car entry)
			      (list->vector
			       (map (lambda (node)
				      `(("range" . ,(node-range (cadr entry) node))
					("newText" . ,name)))
				    (cddr entry)))))
		      (occurrences params))))))))

;;;; Document symbols

(define (document-symbols params)
  (let ((document (find-document (json-ref params "textDocument" "uri"))))
    (if document
	(let ((check (document-check document)))
	  (list->vector
	   (map (lambda (definition)
		  (let ((node (car definition))
			(form (caddr definition)))
		    `(("name" . ,(symbol->string (node-datum node)))
		      ("kind" . ,(case (cadr definition)
				 ((procedure macro) 12)
				 ((record) 23)
				 (else 13)))
		      ("range" . ,(node-range check form))
		      ("selectionRange" . ,(node-range check node)))))
		(check-definitions check))))
	'null)))

;;;; Formatting: the REPL's indentation

(define (formatting params)
  (format-lines params 0 #f))

(define (range-formatting params)
  (let ((range (json-ref params "range")))
    (format-lines params
		  (json-ref range "start" "line")
		  (let ((end (json-ref range "end")))
		    (if (and (= (json-ref end "character") 0)
			     (> (json-ref end "line") (json-ref range "start" "line")))
			(- (json-ref end "line") 1)
			(json-ref end "line"))))))

;;; Edits that indent lines FIRST to LAST (#f: the end) as the line
;;; editor would a new line there, given the lines above as they will be.
;;; A line in a string or a #| comment is left alone, and so is one that
;;; starts with ;;;.  Blank lines lose their blanks.
(define (format-lines params first last)
  (let ((document (find-document (json-ref params "textDocument" "uri"))))
    (if (not document)
	'null
	(let loop ((lines (split-lines (document-text document)))
		   (number 0)
		   (form "")			;the lines of the form, as they will be
		   (edits '()))
	  (if (or (null? lines) (and last (> number last)))
	      (list->vector (reverse! edits))
	      (let* ((line (car lines))
		     (end (if (string-suffix? "\r" line)
			      (- (string-length line) 1)
			      (string-length line)))
		     (old (leading-blanks line))
		     (blank? (= old end))
		     (keep? (or (not (eq? (car (scan form (string-length form))) 'code))
				(string-prefix? ";;;" (string-tail line old))))
		     (indent (cond (keep? old)
				   (blank? 0)
				   (else (indentation form (string-length form)))))
		     (new-line (if keep?
				   line
				   (string-append (make-string indent #\space)
						  (string-tail line old)))))
		(loop (cdr lines)
		      (+ number 1)
		      (let* ((next (string-append form new-line "\n"))
			     (state (scan next (string-length next))))
			;; Back at the top level: the next form starts anew.
			(if (and (eq? (car state) 'code) (null? (cdr state))) "" next))
		      (if (and (>= number first) (not keep?) (not (string=? new-line line)))
			  (cons (indent-edit number line (if blank? end old)
					     (make-string indent #\space))
				edits)
			  edits))))))))

(define (indent-edit number line end new)	;replace LINE's first END characters
  `(("range" . (("start" . (("line" . ,number) ("character" . 0)))
	      ("end" . (("line" . ,number) ("character" . ,(units-between line 0 end))))))
    ("newText" . ,new)))

(define (split-lines text)		;without their LF; a CR stays
  (burst-string text #\newline #f))

(define (leading-blanks line)
  (let loop ((i 0))
    (if (and (< i (string-length line)) (memv (string-ref line i) '(#\space #\tab)))
	(loop (+ i 1))
	i)))

;;;; The table

(define request-handlers
  `(("initialize" . ,initialize)
    ("shutdown" . ,shutdown)
    ("textDocument/completion" . ,completion)
    ("completionItem/resolve" . ,completion-resolve)
    ("textDocument/hover" . ,hover)
    ("textDocument/signatureHelp" . ,signature-help)
    ("textDocument/definition" . ,definition)
    ("textDocument/references" . ,references)
    ("textDocument/documentHighlight" . ,document-highlight)
    ("textDocument/prepareRename" . ,prepare-rename)
    ("textDocument/rename" . ,rename)
    ("textDocument/documentSymbol" . ,document-symbols)
    ("textDocument/formatting" . ,formatting)
    ("textDocument/rangeFormatting" . ,range-formatting)))

(define notification-handlers
  `(("initialized" . ,initialized)
    ("textDocument/didSave" . ,did-save)
    ("exit" . ,exit-notification)
    ("textDocument/didOpen" . ,did-open)
    ("textDocument/didChange" . ,did-change)
    ("textDocument/didClose" . ,did-close)
    ("$/publish" . ,publish)
    ("$/warm-up" . ,(lambda (params) params (ide-definitions 'car environment)))))

(define program-name (access program-name (->environment '(runtime command-line))))

;;;; File URIs

(define (uri->path uri)			;or #f
  (and (string-prefix? "file://" uri)
       (system-path (percent-decode (string-tail uri 7)))))

(define (path->uri path)
  (string-append "file://" (percent-encode (uri-path path))))

(define (percent-decode string)
  (let ((bytes (string->utf8 string)))
    (let loop ((i 0) (out '()))
      (cond ((>= i (bytevector-length bytes))
	     (utf8->string (apply bytevector (reverse! out))))
	    ((and (= (bytevector-u8-ref bytes i) 37)
		  (< (+ i 2) (bytevector-length bytes))
		  (string->number (utf8->string (bytevector-copy bytes (+ i 1) (+ i 3))) 16))
	     => (lambda (byte) (loop (+ i 3) (cons byte out))))
	    (else (loop (+ i 1) (cons (bytevector-u8-ref bytes i) out)))))))

(define (percent-encode path)
  (call-with-output-string
    (lambda (port)
      (let ((bytes (string->utf8 path)))
	(do ((i 0 (+ i 1)))
	    ((= i (bytevector-length bytes)))
	  (let ((byte (bytevector-u8-ref bytes i)))
	    (if (or (<= 48 byte 57) (<= 65 byte 90) (<= 97 byte 122)
		    (memv byte '(45 46 95 126 47 58)))
		(write-char (integer->char byte) port)
		(begin
		  (write-char #\% port)
		  (write-string (string-pad-left (string-upcase (number->string byte 16)) 2 #\0)
				port)))))))))

;;;; What differs on Windows: paths

;;; file:///C:/Users/me/a%20b.scm is C:\Users\me\a b.scm, which MIT writes
;;; c:\users\me\a b.scm: paths are the same whatever their case and
;;; slashes.

(define (system-path path)		;/C:/a/b -> C:/a/b
  (if (and (>= (string-length path) 3)
	   (char=? (string-ref path 0) #\/)
	   (char-alphabetic? (string-ref path 1))
	   (char=? (string-ref path 2) #\:))
      (string-tail path 1)
      path))

(define (uri-path path)			;c:\a\b -> /c:/a/b
  (let ((path (forward-slashes path)))
    (if (string-prefix? "/" path) path (string-append "/" path))))

(define (forward-slashes path)
  (list->string (map (lambda (c) (if (char=? c #\\) #\/ c)) (string->list path))))

(define (same-path? a b)
  (string-ci=? (forward-slashes a) (forward-slashes b)))

(define (absolute-path? path)
  (or (string-prefix? "/" path)
      (string-prefix? "\\" path)
      (and (>= (string-length path) 2)
	   (char-alphabetic? (string-ref path 0))
	   (char=? (string-ref path 1) #\:))))

(define (path-directory path)		;with its last slash
  (let loop ((i (string-length path)))
    (cond ((= i 0) "")
	  ((memv (string-ref path (- i 1)) '(#\/ #\\)) (string-head path i))
	  (else (loop (- i 1))))))
