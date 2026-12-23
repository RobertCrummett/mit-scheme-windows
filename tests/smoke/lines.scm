#!/usr/bin/env mit-scheme
;;; For the smoke target's message checks: an error's line is its
;;; form's, past comments of every kind (line 9).
#| A block
   comment |#
#;(an ignored
   form)

(car 1)
