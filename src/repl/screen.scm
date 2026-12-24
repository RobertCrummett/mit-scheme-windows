;;;; The session: what the console was given, and in which styles
;;;
;;; Loaded with line-edit.scm, into the same environment.
;;;
;;; Text on the console has a style: a name, such as procedure or note.
;;; How a style looks (styles.scm) is a setting, and can change at any
;;; prompt.  So the session is recorded, as text and the names of its
;;; styles, and what the terminal shows is only a view of the record: when
;;; the styles change, repaint! shows it again in the new ones.  Colours
;;; are never recorded, except those that a program's own output has.
;;;
;;; It does so in one of two ways:
;;;
;;; - In place.  While all of the session is on the screen, the screen is
;;;   read back, and each recorded row found there is written again where
;;;   it is.  Nothing else is touched.
;;;
;;; - By replaying the session.  No program can change the lines that have
;;;   scrolled off the top, nor know where rows are once the window has been
;;;   resized (the console host and the terminal each wrap them anew).  A
;;;   program can only erase it all, and write it again.  That erases also
;;;   what the terminal kept from before Scheme started, but for the last
;;;   screenful, which is recorded at the start; so it is done only when the
;;;   first way cannot show all of the session, and never if the setting
;;;   scrollback is #f.

(declare (usual-integrations))

;;;; Styles in force

(define style-codes '())		;((style-name . escape-sequence) ...)
(define styles-changed? #f)		;since the last repaint!

(define (set-styles! codes)
  (if (not (equal? codes style-codes))
      (begin
	(set! style-codes codes)
	(set! styles-changed? #t))))

(define (style-code name)		;#f: NAME shows as plain text
  (let ((entry (assq name style-codes)))
    (cond (entry (cdr entry))
	  ;; A procedure's name where it is defined.
	  ((eq? name 'defined-procedure)
	   (or (style-code 'definition) (style-code 'procedure)))
	  (else #f))))

;; What to write to change to the style NAME (#f: plain) from any other.
(define (style-escape name)
  (or (and name (style-code name)) sgr-reset))

;;;; Writing

(define port-previous
  (environment-lookup (->environment '(runtime port)) 'textual-port-previous))
(define set-port-previous!
  (environment-lookup (->environment '(runtime port)) 'set-textual-port-previous!))

(define current-style #f)		;of what is being written
(define current-escape sgr-reset)	;as the terminal was last told

;; NAME's style from here on; #f: plain.
(define (write-style port name)
  (set! current-style name)
  (record-style! name)
  (let ((escape (style-escape name)))
    (if (not (string=? escape current-escape))
	(begin
	  (set! current-escape escape)
	  (write-unrecorded escape port)))))

;; In case something was cut short, or changed the colours itself.
(define (reset-style!)
  (set! current-style #f)
  (set! current-escape sgr-reset)
  (record-style! #f))

;; Do THUNK in NAME's style; then the style before it comes back (the
;; value's, say, after the note ";Value:").
(define (with-style port name thunk)
  (let ((outer current-style))
    (dynamic-wind (lambda () (write-style port name))
		  thunk
		  (lambda () (write-style port outer)))))

;; Write STRING, which moves the cursor, sets colours, or is recorded in
;; another way.  It does not count as text: fresh-line still sees the
;; character before it.
(define (write-unrecorded string port)
  (let ((previous (port-previous port)))
    (fluid-let ((recording? #f))
      (write-string string port))
    (set-port-previous! port previous)))

;;;; The record

;;; The characters written, RECORD-END of them, in RECORD, and where the
;;; style changed, newest first: ((index . name) ...).  It grows as needed,
;;; and when it has RECORD-LIMIT characters drops the oldest half: more
;;; lines than terminals keep.

(define record-limit 1048576)
(define record #f)			;#f: nothing is recorded
(define record-end 0)
(define record-styles '())
(define record-clears '())		;where the screen was cleared, newest first
(define recording? #t)

;; Where the text starts whose rows are where they were written: after the
;; screen was last cleared, or the window resized.
(define placed-from 0)

;; Whether the record is of all since Scheme started, and what the screen
;; showed then.
(define whole-session? #f)
(define text-before "")

;; The rows of the input being edited, which is drawn again at every key;
;; they go into the record when it is left.  Each is a list of
;; (style-name . string).
(define drawn-rows '())

;; WHOLE?: Scheme is starting.
(define (start-record! port whole?)
  (set! record (make-string 65536 #\space))
  (set! record-end 0)
  (set! record-styles (list (cons 0 current-style)))
  (set! record-clears '())
  (set! drawn-rows '())
  (set! placed-from 0)
  (set! recorded-size (window-size port))
  (set! whole-session? whole?)
  (set! text-before
	(or (and whole?
		 (let ((screen (read-screen)))
		   (and screen (rows->text (cdr screen)))))
	    "")))

(define (stop-record!)
  (set! record #f)
  (set! text-before "")
  (set! drawn-rows '()))

(define (rows->text rows)
  (decorated-string-append "" "\n" "" (map string-trim-right rows)))

(define recorded-size #f)

(define (window-size port)
  (cons (output-port/x-size port) (output-port/y-size port)))

(define (check-size! port)
  (let ((size (window-size port)))
    (if (not (equal? size recorded-size))
	(begin
	  (set! recorded-size size)
	  (record-drawn-rows!)
	  (set! placed-from record-end)))))

;; Clear the screen.  The microcode's way scrolls its lines into the
;; terminal's scrollback, as far as the cursor.
(define (clear-screen! port)
  (flush-output port)
  (fluid-let ((recording? #f))
    (write-string ((make-primitive-procedure 'tty-command-clear 0)) port)
    (flush-output port))
  (set! drawn-rows '())
  (set! record-clears (cons record-end record-clears))
  (set! placed-from record-end))

;; The operations that write as those of the port type TYPE do, and record
;; it, for a type made from TYPE.
(define (recording-operations type)
  (define (operation name) (textual-port-type-operation type name))
  (let ((write-char (operation 'write-char))
	(write-substring (operation 'write-substring)))
    `((write-char
       ,(lambda (port char)
	  (let ((n (write-char port char)))
	    (if (and recording? record)
		(record-char! char))
	    n)))
      (write-substring
       ,(lambda (port string start end)
	  (let ((n (write-substring port string start end)))
	    (if (and recording? record n)
		(record-substring! string start (+ start n)))
	    n)))
      (flush-output ,(operation 'flush-output))
      (discretionary-flush-output ,(operation 'discretionary-flush-output)))))

;; Likewise for reading: what is typed when a program reads the console is
;; echoed by the microcode, a line at a time.
(define (echo-recording-operations type)
  (define (operation name) (textual-port-type-operation type name))
  (let ((read-char (operation 'read-char))
	(read-substring (operation 'read-substring))
	(unread-char (operation 'unread-char))
	(unread? #f))			;the next character was read before
    (define (echoed? port)
      (and recording? record (eq? 'cooked (input-port-terminal-mode port))))
    `((char-ready? ,(operation 'char-ready?))
      (peek-char ,(operation 'peek-char))
      (read-char
       ,(lambda (port)
	  (let ((char (read-char port)))
	    (if (and (char? char) (not unread?) (echoed? port))
		(record-char! char))
	    (set! unread? #f)
	    char)))
      (read-substring
       ,(lambda (port string start end)
	  (let ((n (read-substring port string start end)))
	    (if (and n (> n 0) (echoed? port))
		(let ((start (if unread? (+ start 1) start))
		      (end (+ start n)))
		  (if (< start end)
		      (record-substring! string start end))))
	    (set! unread? #f)
	    n)))
      (unread-char
       ,(lambda (port char)
	  (unread-char port char)
	  (set! unread? #t))))))

(define (record-char! char)
  (record-drawn-rows!)
  (make-room! 1)
  (string-set! record record-end char)
  (set! record-end (+ record-end 1)))

(define (record-substring! string start end)
  (record-drawn-rows!)
  (append-to-record! string start end))

(define (append-to-record! string start end)
  (let* ((start (max start (- end (quotient record-limit 2))))
	 (n (- end start)))
    (make-room! n)
    (string-copy! record record-end string start end)
    (set! record-end (+ record-end n))))

(define (record-style! name)
  (if record
      (begin
	(record-drawn-rows!)
	(mark-style! name))))

(define (mark-style! name)
  (if (not (eq? name (cdar record-styles)))
      (set! record-styles (cons (cons record-end name) record-styles))))

(define (make-room! n)
  (let ((size (string-length record)))
    (if (> (+ record-end n) size)
	(if (< size record-limit)
	    (let ((larger (make-string (* 2 size) #\space)))
	      (string-copy! larger 0 record 0 record-end)
	      (set! record larger)
	      (make-room! n))
	    (drop-from-record! (- record-end (quotient (- size n) 2)))))))

(define (drop-from-record! dropped)
  (let ((kept (substring record dropped record-end)))
    (string-copy! record 0 kept)
    (set! record-end (string-length kept))
    (set! placed-from (max 0 (- placed-from dropped)))
    (set! text-before "")
    (set! record-clears
	  (filter (lambda (index) (> index 0))
		  (map (lambda (index) (- index dropped)) record-clears)))
    (set! record-styles
	  (let loop ((styles record-styles) (newer '()))
	    (let ((index (- (caar styles) dropped))
		  (name (cdar styles)))
	      (if (> index 0)
		  (loop (cdr styles) (cons (cons index name) newer))
		  (append (reverse newer) (list (cons 0 name)))))))))

(define (record-drawn-rows!)
  (if (pair? drawn-rows)
      (let ((rows drawn-rows)
	    (outer (cdar record-styles)))
	(set! drawn-rows '())
	(if record
	    (begin
	      (for-each
	       (lambda (row)
		 (for-each (lambda (run)
			     (mark-style! (car run))
			     (append-to-record! (cdr run) 0 (string-length (cdr run))))
			   row)
		 (append-to-record! "\n" 0 1))
	       rows)
	      (mark-style! outer))))))

;;;; Rows

;;; A row of the screen as the record has it: its key, which is what to
;;; look for on the screen, or #f if it is not to be written; the text,
;;; with its escape sequences; and whether it goes on from the row above,
;;; because that was full.

(define-structure row key text continued?)

;; The recorded rows on a screen WIDTH columns wide, the last first, from
;; the character START on.
(define (recorded-rows width start)
  (let ((styles (list->vector (reverse record-styles)))
	(rows '())
	(chars '())			;of this row, last first
	(pieces '())			;its text, last first
	(column 0)
	(continued? #f)
	(name #f)			;the style's name, and
	(own "")			;colours the program chose itself
	(escape sgr-reset)		;for the two
	(escape-due? #t))		;it is not yet in PIECES
    (define (set-style! new-name new-own)
      (set! name new-name)
      (set! own new-own)
      (set! escape (string-append (style-escape name) own))
      (set! escape-due? #t))
    (define (end-row! full?)
      (set! rows
	    (cons (make-row (if (every one-column? chars)
				(text-key (list->string (reverse chars)))
				#f)
			    (apply string-append (reverse pieces))
			    continued?)
		  rows))
      (set! chars '())
      (set! pieces '())
      (set! column 0)
      (set! escape-due? #t)
      (set! continued? full?))
    (define (put! char)
      (let ((columns (if (combining? char) 0 1)))
	(if (> (+ column columns) width)
	    (end-row! #t))
	(if escape-due?
	    (begin
	      (set! escape-due? #f)
	      (set! pieces (cons escape pieces))))
	(set! chars (cons char chars))
	(set! pieces (cons (string char) pieces))
	(set! column (+ column columns))))
    (define (own-colours! parameters)
      (if (member parameters '("" "0"))
	  (set-style! #f "")
	  (set-style! name
		      (string-append own (string #\escape) "[" parameters "m"))))
    (let loop ((i start) (s 0))
      (cond ((and (< s (vector-length styles))
		  (<= (car (vector-ref styles s)) i))
	     (set-style! (cdr (vector-ref styles s)) "")
	     (loop i (+ s 1)))
	    ((< i record-end)
	     (let ((char (string-ref record i)))
	       (cond ((char=? char #\newline) (end-row! #f))
		     ((char=? char #\tab)
		      (do ((n (- 8 (modulo column 8)) (- n 1)))
			  ((= n 0))
			(put! #\space)))
		     ((char=? char #\escape)
		      (let ((end (control-sequence-end i)))
			(if end
			    (begin
			      (if (char=? (string-ref record end) #\m)
				  (own-colours! (substring record (+ i 2) end)))
			      (set! i end)))))
		     ;; Others that move the cursor give a row that will not
		     ;; be found on the screen.
		     ((char<? char #\space) #f)
		     (else (put! char)))
	       (loop (+ i 1) s)))))
    (end-row! #f)
    rows))

;; The index of the last character of the control sequence (ESC [ ...) at
;; START in the record, or #f if there is none.
(define (control-sequence-end start)
  (and (< (+ start 1) record-end)
       (char=? (string-ref record (+ start 1)) #\[)
       (let loop ((i (+ start 2)))
	 (and (< i record-end)
	      (let ((char (string-ref record i)))
		(cond ((char<=? #\@ char #\~) i)
		      ((char<=? #\space char #\?) (loop (+ i 1)))
		      (else #f)))))))

;; Whether CHAR surely takes one column, if any: others, such as Chinese
;; and emoji, may take two, and a row of them could spill onto the next.
(define (one-column? char)
  (let ((code (char->integer char)))
    (or (< code #x1100)
	(<= #x2010 code #x2319)		;punctuation, arrows, mathematics
	(<= #x2500 code #x25FC)		;lines and boxes
	(<= #x27C0 code #x2AFF))))	;more mathematics

(define (combining? char)
  (and (>= (char->integer char) #x300)
       (memq (char-general-category char) '(mark:nonspacing mark:enclosing))
       #t))

;; TEXT without its accents, which consoles keep in different ways, and
;; without the spaces at its end.
(define (text-key text)
  (string-trim-right (list->string (remove combining? (string->list text)))))

;; Whether KEY is what a row of the screen shows; the console gives
;; U+FFFD for a character that it cannot give.
(define (row-shown? key shown)
  (let ((n (string-length key)))
    (and (= n (string-length shown))
	 (let loop ((i 0))
	   (or (= i n)
	       (let ((char (string-ref shown i)))
		 (and (or (char=? char (string-ref key i))
			  (char=? char unknown-char))
		      (loop (+ i 1)))))))))

(define unknown-char (integer->char #xFFFD))

;;;; Repainting

;; The cursor's column, and the text of the window's rows as far as the
;; cursor's, top first: (column row ...); or #f if they cannot be read.
(define (read-screen)
  (let ((read (make-primitive-procedure 'tty-read-screen 0)))
    (and (implemented-primitive-procedure? read)
	 (let ((screen (read)))
	   (and screen
		(cons (car screen)
		      ((string-splitter 'delimiter #\newline 'allow-runs? #f)
		       (string-from-primitive (cdr screen)))))))))

;; If the styles have changed, show the session in the new ones.  The
;; cursor must not be in the input being edited.
(define (repaint! port)
  (if record
      (begin
	(check-size! port)
	(if styles-changed?
	    (begin
	      (set! styles-changed? #f)
	      (record-drawn-rows!)
	      (flush-output port)
	      ;; An error must not keep the prompt from coming.
	      (call-with-current-continuation
	       (lambda (k)
		 (bind-condition-handler (list condition-type:error)
		     (lambda (condition)
		       (trace "repaint" (condition/report-string condition))
		       (k #f))
		   (lambda ()
		     (let ((replay? (and scrollback? whole-session?)))
		       (if (not (repaint-in-place! port (not replay?)))
			   (if replay? (replay! port)))))))))))))

;; Write the rows that are on the screen again where they are, and return
;; #t; or, unless PART? is true, return #f if that is not all of the
;; session.
(define (repaint-in-place! port part?)
  (let* ((width (output-port/x-size port))
	 (height (output-port/y-size port))
	 (start (max placed-from
		     (- record-end (* 2 (+ width 1) (+ height 1))))))
    (and (or part? (= start 0))
	 (let ((screen (read-screen)))
	   (and screen
		(let* ((shown (list->vector (map text-key (cdr screen))))
		       (rows (recorded-rows width start))
		       (found (find-rows rows shown)))
		  (and (or part?
			   (= (length found)
			      (count (lambda (row)
				       (not (equal? "" (row-key row))))
				     rows)))
		       (begin
			 (write-unrecorded
			  (painting found (- (vector-length shown) 1) (car screen))
			  port)
			 (flush-output port)
			 #t))))))))

;; Erase the screen and the scrollback, and write the session again.
(define (replay! port)
  (define (escape . parts)
    (apply string-append (string #\escape) "[" parts))
  (let ((clears (reverse record-clears)))
    (write-unrecorded (string-append (escape "?25l") sgr-reset (escape "H")
				     (escape "2J") (escape "3J")
				     text-before)
		      port)
    (let loop ((start 0) (clears clears))
      (write-unrecorded
       (recorded-text start (if (pair? clears) (car clears) record-end))
       port)
      (flush-output port)
      (if (pair? clears)
	  (begin
	    (write-unrecorded ((make-primitive-procedure 'tty-command-clear 0))
			      port)
	    (flush-output port)
	    (loop (car clears) (cdr clears)))))
    (write-unrecorded (string-append sgr-reset (escape "?25h")) port)
    (flush-output port)
    (set! placed-from (if (pair? record-clears) (car record-clears) 0))))

;; The recorded text from START to END, in the styles in force.
(define (recorded-text start end)
  (let loop ((styles record-styles) (end end) (pieces '()))
    ;; The newest first.
    (let ((from (max start (caar styles))))
      (let ((pieces
	     (if (< from end)
		 (cons* (style-escape (cdar styles))
			(without-bells (substring record from end))
			pieces)
		 pieces)))
	(if (<= (caar styles) start)
	    (apply string-append pieces)
	    (loop (cdr styles) (min from end) pieces))))))

(define (without-bells string)
  (if (string-find-next-char string #\alarm)
      (list->string (remove (lambda (char) (char=? char #\alarm))
			    (string->list string)))
      string))

;; Which of ROWS (the last first) are where in the vector SHOWN: a list of
;; (index . row), top first.  It is the longest common subsequence of the
;; two, so rows only one of them has do no harm.
(define (find-rows rows shown)
  (let* ((n (vector-length shown))
	 (rows (list->vector (list-head rows (min (length rows) (* 4 n)))))
	 (m (vector-length rows))
	 (table (make-initialized-vector (+ m 1)
		  (lambda (i) i (make-vector (+ n 1) 0)))))
    ;; TABLE[i][j]: how many of the rows from I on (upwards) are among the
    ;; first J of SHOWN.
    (define (count i j) (vector-ref (vector-ref table i) j))
    (define (same? i j)
      (let ((key (row-key (vector-ref rows i))))
	(and key
	     (not (string-null? key))
	     (row-shown? key (vector-ref shown j)))))
    (do ((i (- m 1) (- i 1)))
	((< i 0))
      (do ((j 1 (+ j 1)))
	  ((> j n))
	(vector-set! (vector-ref table i)
		     j
		     (if (same? i (- j 1))
			 (+ 1 (count (+ i 1) (- j 1)))
			 (max (count (+ i 1) j) (count i (- j 1)))))))
    (let loop ((i 0) (j n) (found '()))
      (cond ((or (= i m) (= j 0)) found)
	    ((same? i (- j 1))
	     (loop (+ i 1) (- j 1) (cons (cons (- j 1) (vector-ref rows i)) found)))
	    ((>= (count (+ i 1) j) (count i (- j 1))) (loop (+ i 1) j found))
	    (else (loop i (- j 1) found))))))

;; What to write to paint FOUND, with the cursor in the row BOTTOM and at
;; COLUMN, where it goes back.  Only moves from where the cursor is, up and
;; down, are used: every terminal has them.  A row that goes on from the
;; one above is written straight after it, so that the terminal still knows
;; the two for one line (when copying, say).
(define (painting found bottom column)
  (define (move count direction)
    (if (> count 0)
	(string-append (string #\escape) "[" (number->string count) direction)
	""))
  (let loop ((found found) (at bottom) (above #f) (pieces '()))
    (if (pair? found)
	(let ((index (caar found))
	      (row (cdar found)))
	  (loop (cdr found)
		index
		row
		(cons* (row-text row)
		       (if (and above (row-continued? row) (= index (+ at 1)))
			   ""
			   (string-append "\r"
					  (move (- at index) "A")
					  (move (- index at) "B")))
		       pieces)))
	(apply string-append
	       (reverse (cons* (move column "C")
			       (move (- bottom at) "B")
			       "\r"
			       sgr-reset
			       pieces))))))
