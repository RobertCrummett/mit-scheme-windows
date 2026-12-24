;;; For the smoke target's message checks: line 4 here calls a procedure
;;; that loaded.scm defines, and the error is on its line 4.
(load "loaded.scm")
(first-of 1)
