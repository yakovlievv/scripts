;;; lesson-roll.el --- Weekly lesson roll for tutoring lesson_plan files -*- lexical-binding: t -*-
;;
;; Run with:  emacs --batch -Q -l lesson-roll.el
;;
;; For every roam file tagged :lesson_plan: (and not :inactive:) that has a
;; #+SCHEDULE: line:
;;   1. Create `* NOPLAN Lesson N (title)' + SCHEDULED: headings for every scheduled slot from
;;      now through the Sunday of NEXT week (idempotent: only slots after the
;;      latest existing lesson are added).
;;   2. Archive past lessons, keeping the 10 most recent past ones, using
;;      org's own archiver into ~/org/archive/arch_<file>::.
;;
;; Students whose latest lesson is older than `lesson-roll-dormant-days' are
;; skipped for creation (create one lesson by hand with SPC l n to restart).
;;
;; Env: LESSON_ROLL_ORG_DIR overrides ~/org (used for dry runs on a copy).

(require 'org)
(require 'org-archive)
(require 'cl-lib)

(defvar lesson-roll-org-dir
  (file-name-as-directory
   (expand-file-name (or (getenv "LESSON_ROLL_ORG_DIR") "~/org"))))
(defvar lesson-roll-keep 10 "Past lessons to keep in each file.")
(defvar lesson-roll-dormant-days 28)

(setq system-time-locale "C"
      org-directory lesson-roll-org-dir
      org-archive-location
      (concat (expand-file-name "archive/arch_%s" lesson-roll-org-dir) "::")
      make-backup-files nil
      auto-save-default nil)

(defconst lesson-roll--heading-re
  "^\\* \\(?:[A-Z]+ \\)?Lesson \\([0-9]+\\)\\_>"
  "A top-level lesson heading, with or without a TODO keyword.")

(defconst lesson-roll--stamp-re
  "<\\([0-9]\\{4\\}\\)-\\([0-9]\\{2\\}\\)-\\([0-9]\\{2\\}\\) [A-Za-z]+ \\([0-9]+\\):\\([0-9]+\\)\\(?:-\\([0-9]+\\):\\([0-9]+\\)\\)?>"
  "A lesson timestamp: in the heading (old format) or on its SCHEDULED: line.")

;; Same parser as my/parse-schedule in the Doom config.
(defun lesson-roll--parse-schedule (schedule-str)
  (let ((day-to-num (lambda (d)
                      (pcase (downcase (string-trim d))
                        ("sun" 0) ("mon" 1) ("tue" 2) ("wed" 3)
                        ("thu" 4) ("fri" 5) ("sat" 6)))))
    (if (string-match-p "," schedule-str)
        (let* ((first-segment (string-trim (car (split-string schedule-str ","))))
               (first-parts (split-string first-segment)))
          (if (= 1 (length first-parts))
              (let* ((parts (split-string (string-trim schedule-str)))
                     (time-str (cadr parts)))
                (mapcar (lambda (d) (cons (funcall day-to-num d) time-str))
                        (split-string (car parts) ",")))
            (mapcar (lambda (seg)
                      (let ((parts (split-string (string-trim seg))))
                        (cons (funcall day-to-num (car parts)) (cadr parts))))
                    (split-string schedule-str ","))))
      (let ((parts (split-string (string-trim schedule-str))))
        (list (cons (funcall day-to-num (car parts)) (cadr parts)))))))

(defun lesson-roll--keyword (name)
  (cadr (assoc name (org-collect-keywords (list name)))))

(defun lesson-roll--lessons ()
  "List of (num start end pos) for dated top-level Lesson headings, file order.
The date comes from the heading itself (`* Lesson N <...>') or from the
SCHEDULED: line right under it (`* PLANNED Lesson N (name)')."
  (save-excursion
    (goto-char (point-min))
    (let (acc)
      (while (re-search-forward lesson-roll--heading-re nil t)
        (let ((num (string-to-number (match-string 1)))
              (pos (match-beginning 0)))
          (when (or (re-search-forward lesson-roll--stamp-re (line-end-position) t)
                    (and (zerop (forward-line 1))
                         (looking-at "[ \t]*SCHEDULED: *")
                         (re-search-forward lesson-roll--stamp-re (line-end-position) t)))
            (let* ((y (string-to-number (match-string 1)))
                   (mo (string-to-number (match-string 2)))
                   (d (string-to-number (match-string 3)))
                   (sh (string-to-number (match-string 4)))
                   (sm (string-to-number (match-string 5)))
                   (eh (if (match-string 6) (string-to-number (match-string 6)) sh))
                   (em (if (match-string 7) (string-to-number (match-string 7)) sm)))
              (push (list num
                          (encode-time (list 0 sm sh d mo y nil -1 nil))
                          (encode-time (list 0 em eh d mo y nil -1 nil))
                          pos)
                    acc)))
          (goto-char pos)
          (forward-line 1)))
      (nreverse acc))))

(defun lesson-roll--max-num ()
  "Highest N among `* Lesson N' headings, with or without a timestamp."
  (save-excursion
    (goto-char (point-min))
    (let ((m 0))
      (while (re-search-forward "^\\* \\(?:[A-Z]+ \\)?Lesson \\([0-9]+\\)" nil t)
        (setq m (max m (string-to-number (match-string 1)))))
      m)))

(defun lesson-roll--horizon-end (now)
  "End (exclusive) of the Sunday of next week, i.e. Monday 00:00 two weeks out."
  (let* ((dt (decode-time now))
         (dow (nth 6 dt))
         (to-next-mon (let ((n (mod (- 8 dow) 7))) (if (= n 0) 7 n))))
    (encode-time (list 0 0 0 (+ (nth 3 dt) to-next-mon 7) (nth 4 dt) (nth 5 dt) nil -1 nil))))

(defun lesson-roll--slots (entries from to)
  "Scheduled (start-time . stamp-string) slots with FROM < start < TO."
  (let* ((dt (decode-time from))
         acc)
    (dotimes (i 15)
      (let* ((day (encode-time (list 0 0 12 (+ (nth 3 dt) i) (nth 4 dt) (nth 5 dt) nil -1 nil)))
             (ddt (decode-time day))
             (dow (nth 6 ddt)))
        (dolist (e entries)
          (when (and (eql (car e) dow) (cdr e))
            (let* ((tm (split-string (car (split-string (cdr e) "-")) ":"))
                   (start (encode-time (list 0 (string-to-number (cadr tm))
                                             (string-to-number (car tm))
                                             (nth 3 ddt) (nth 4 ddt) (nth 5 ddt) nil -1 nil))))
              (when (and (time-less-p from start) (time-less-p start to))
                (push (cons start (format-time-string
                                   (concat "<%Y-%m-%d %a " (cdr e) ">") start))
                      acc)))))))
    (sort acc (lambda (a b) (time-less-p (car a) (car b))))))

(defun lesson-roll--create (now name)
  (let* ((sched (lesson-roll--keyword "SCHEDULE"))
         (title (lesson-roll--keyword "TITLE"))
         (lessons (lesson-roll--lessons))
         (latest (car (last (sort (copy-sequence lessons)
                                  (lambda (a b) (time-less-p (nth 1 a) (nth 1 b)))))))
         (created 0))
    (cond
     ((null sched) (message "  %s: no #+SCHEDULE:, skipped" name))
     ((and latest
           (time-less-p (nth 1 latest)
                        (time-subtract now (days-to-time lesson-roll-dormant-days))))
      (message "  %s: dormant (last lesson %s), skipped — SPC l n to restart"
               name (format-time-string "%Y-%m-%d" (nth 1 latest))))
     (t
      (let* ((from (if (and latest (time-less-p now (nth 1 latest))) (nth 1 latest) now))
             (num (lesson-roll--max-num)))
        (dolist (slot (lesson-roll--slots (lesson-roll--parse-schedule sched)
                                          from (lesson-roll--horizon-end now)))
          (setq num (1+ num) created (1+ created))
          (goto-char (point-max))
          (unless (bolp) (insert "\n"))
          ;; Same shape as my/create-next-lesson (SPC l n) in the Doom config.
          (insert (format "* NOPLAN Lesson %d%s\nSCHEDULED: %s\n** Pre-lesson [0/0]\n** Lesson\n** Post-lesson\n"
                          num (if title (format " (%s)" title) "") (cdr slot)))
          (message "  %s: + Lesson %d %s" name num (cdr slot))))))
    created))

(defun lesson-roll--archive (now name)
  (let* ((past (cl-remove-if-not (lambda (l) (time-less-p (nth 2 l) now))
                                 (lesson-roll--lessons)))
         (past (sort past (lambda (a b) (< (car a) (car b)))))
         (drop (butlast past lesson-roll-keep))
         (n 0))
    ;; Archive from the bottom up so earlier positions stay valid.
    (dolist (l (sort (copy-sequence drop) (lambda (a b) (> (nth 3 a) (nth 3 b)))))
      (goto-char (nth 3 l))
      (org-archive-subtree)
      (setq n (1+ n))
      (message "  %s: archived Lesson %d" name (car l)))
    n))

(defun lesson-roll--files ()
  (cl-remove-if-not
   (lambda (f)
     (with-temp-buffer
       (insert-file-contents f nil 0 4000)
       (let ((case-fold-search t))
         (and (re-search-forward "^#\\+filetags:.*:lesson_plan:" nil t)
              (not (string-match-p ":inactive:" (thing-at-point 'line t)))))))
   (directory-files (expand-file-name "roam" lesson-roll-org-dir) t "\\.org\\'")))

(defun lesson-roll-run ()
  (let ((now (current-time)) (tc 0) (ta 0))
    (message "lesson-roll %s (org dir %s)" (format-time-string "%F %R" now) lesson-roll-org-dir)
    (dolist (f (lesson-roll--files))
      (let ((name (file-name-base f)))
        (condition-case err
            (with-current-buffer (find-file-noselect f)
              (let ((org-startup-folded nil))
                (org-mode))
              (save-excursion
                (cl-incf tc (lesson-roll--create now name))
                (cl-incf ta (lesson-roll--archive now name)))
              (when (buffer-modified-p) (save-buffer)))
          (error (message "  %s: ERROR %s" name (error-message-string err))))))
    ;; org-archive leaves archive buffers open; save them all.
    (save-some-buffers t)
    (message "lesson-roll done: %d created, %d archived" tc ta)))

(lesson-roll-run)
