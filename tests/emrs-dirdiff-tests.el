;;; emrs-dirdiff-tests.el --- ERT suite for emrs-dirdiff  -*- lexical-binding: t; -*-

;;; Commentary:

;; Run with tests/run-ert.sh.  The module must be installed as
;; emrs-dirdiff-module on `load-path' (the script does that).

;;; Code:

(require 'ert)
(require 'lisp-mnt)
(require 'emrs-dirdiff)

;; emrs-dirdiff resolves both roots with `file-truename'; resolve the
;; temporary directory too (on macOS /var is a link to /private/var), so
;; paths the tests build compare equal to the buffer's.
(setq temporary-file-directory (file-name-as-directory
                                (file-truename temporary-file-directory)))

(defun emrs-dirdiff-test--wait (pred &optional seconds)
  "Wait up to SECONDS (default 10) until PRED returns non-nil; return it."
  (let ((deadline (+ (float-time) (or seconds 10))))
    (while (and (not (funcall pred)) (< (float-time) deadline))
      (accept-process-output nil 0.05))
    (funcall pred)))

(ert-deftest emrs-dirdiff-test-loads ()
  "emrs-dirdiff.el and emrs.el load."
  (should (featurep 'emrs-dirdiff))
  (should (featurep 'emrs)))

(ert-deftest emrs-dirdiff-test-start-and-stop ()
  "An instance on two directories reaches `running', then stops."
  (let ((a (make-temp-file "emrs-dirdiff-a" t))
        (b (make-temp-file "emrs-dirdiff-b" t))
        (exit nil)
        (inst nil))
    (unwind-protect
        (progn
          (setq inst (emrs-dirdiff--start a b (lambda (_i status _e) (setq exit status))))
          (should (emrs-dirdiff-test--wait
                   (lambda () (eq (emrs-instance-state inst) 'running))))
          (emrs-dirdiff--stop inst)
          (should (emrs-dirdiff-test--wait (lambda () exit)))
          (should (eq exit 'stopped))
          (should (eq (emrs-instance-state inst) 'stopped)))
      (when (and inst (memq (emrs-instance-state inst) '(starting running)))
        (emrs-dirdiff--stop inst))
      (delete-directory a t)
      (delete-directory b t))))

(ert-deftest emrs-dirdiff-test-start-on-missing-directory-fails ()
  "Starting on a missing directory fails with a message naming the path."
  (let* ((a (make-temp-file "emrs-dirdiff-a" t))
         (missing (expand-file-name "missing" a))
         (exit nil)
         (message nil))
    (unwind-protect
        (let ((inst (emrs-dirdiff--start
                     a missing (lambda (_i status err)
                                 (setq message (plist-get err :message)
                                       exit status)))))
          (should (emrs-dirdiff-test--wait (lambda () exit)))
          (should (eq exit 'failed))
          (should (eq (emrs-instance-state inst) 'failed))
          (should (string-match-p (regexp-quote missing) message)))
      (delete-directory a t))))

(defun emrs-dirdiff-test--put (dir rel content)
  "Write CONTENT to REL below DIR, creating directories.
REL is appended as it is, so a name like ~ stays below DIR."
  (let ((file (concat (file-name-as-directory dir) rel)))
    (make-directory (file-name-directory file) t)
    (with-temp-file file (insert content))))

(defun emrs-dirdiff-test--keys (plist)
  "The keys of PLIST, in order."
  (let (keys)
    (while plist
      (push (car plist) keys)
      (setq plist (cddr plist)))
    (nreverse keys)))

(ert-deftest emrs-dirdiff-test-compare-stream-shapes ()
  "A real :compare streams plists in the shapes the spec documents."
  (let* ((root (make-temp-file "emrs-dirdiff-cmp" t))
         (a (expand-file-name "a" root))
         (b (expand-file-name "b" root))
         (items nil) (end nil) (inst nil))
    (unwind-protect
        (progn
          (dolist (dir (list a b))
            (emrs-dirdiff-test--put dir "same.txt" "same\n")
            (emrs-dirdiff-test--put dir "sub/same2" "s"))
          (emrs-dirdiff-test--put a "changed.txt" "a\nb\nc\n")
          (emrs-dirdiff-test--put b "changed.txt" "a\nB\nc\nd\n")
          (emrs-dirdiff-test--put a "only-a.txt" "x")
          (emrs-dirdiff-test--put b "onlyb/f1" "x")
          (emrs-dirdiff-test--put b "onlyb/g/f2" "x")
          (setq inst (emrs-dirdiff--start a b))
          (emrs-call-stream inst '(:compare :path "" :by :content :ignore-files t
                                            :whitespace nil :hidden t)
                            :on-batch (lambda (batch) (setq items (append items batch)))
                            :on-end (lambda (status _err) (setq end status)))
          (should (emrs-dirdiff-test--wait (lambda () end)))
          (should (eq end 'done))
          (let ((summary (car (last items)))
                (by-path (mapcar (lambda (item) (cons (plist-get item :path) item))
                                 (butlast items))))
            (should (equal (emrs-dirdiff-test--keys summary) '(:summary :files :seconds)))
            (should (eq (plist-get summary :summary) t))
            ;; root: changed.txt, only-a.txt, onlyb, same.txt, sub; sub: same2
            (should (eql (plist-get summary :files) 6))
            (should (floatp (plist-get summary :seconds)))
            (should (equal (sort (mapcar #'car by-path) #'string<)
                           '("" "changed.txt" "only-a.txt" "onlyb" "sub")))
            (let ((changed (cdr (assoc "changed.txt" by-path))))
              (should (equal (emrs-dirdiff-test--keys changed)
                             '(:path :kind :status :a :b :lines)))
              (should (equal (plist-get changed :kind) "file"))
              (should (equal (plist-get changed :status) "changed"))
              (should (equal (plist-get changed :lines) '(2 1)))
              (should (equal (emrs-dirdiff-test--keys (plist-get changed :a)) '(:size :mtime)))
              (should (eql (plist-get (plist-get changed :a) :size) 6))
              (should (floatp (plist-get (plist-get changed :b) :mtime))))
            (let ((only-a (cdr (assoc "only-a.txt" by-path))))
              (should (equal (emrs-dirdiff-test--keys only-a) '(:path :kind :status :a)))
              (should (equal (plist-get only-a :status) "only-a")))
            (let ((onlyb (cdr (assoc "onlyb" by-path))))
              (should (equal (emrs-dirdiff-test--keys onlyb) '(:path :kind :status :b :files :digest)))
              (should (equal (plist-get onlyb :kind) "dir"))
              (should (equal (plist-get onlyb :status) "only-b"))
              (should (eql (plist-get onlyb :files) 2))
              (should (equal (emrs-call-sync inst '(:digest :side :b :paths ("onlyb")) 10)
                             (list (plist-get onlyb :digest)))))
            (should (equal (cdr (assoc "sub" by-path))
                           '(:path "sub" :kind "dir" :status "done" :same 1)))
            (should (equal (cdr (assoc "" by-path))
                           '(:path "" :kind "dir" :status "done" :same 2))))
          (let ((same (emrs-call-sync inst '(:same :dir "") 10)))
            (should (equal (mapcar (lambda (i) (plist-get i :path)) same) '("same.txt")))
            (should (equal (emrs-dirdiff-test--keys (car same)) '(:path :kind :status :a :b)))
            (should (equal (plist-get (car same) :status) "same")))
          (should (null (emrs-call-sync inst '(:cancel) 10))))
      (when (and inst (memq (emrs-instance-state inst) '(starting running)))
        (emrs-dirdiff--stop inst))
      (delete-directory root t))))

;;;; The comparison buffer

(defun emrs-dirdiff-test--fixture (root)
  "Create the trees a and b below ROOT; return (A . B)."
  (let ((a (expand-file-name "a" root))
        (b (expand-file-name "b" root)))
    (dolist (dir (list a b))
      (emrs-dirdiff-test--put dir "same.txt" "same\n")
      (emrs-dirdiff-test--put dir "sub/same2" "s")
      (emrs-dirdiff-test--put dir "deep/er/same3" "s"))
    (emrs-dirdiff-test--put a "changed.txt" "a\nb\nc\n")
    (emrs-dirdiff-test--put b "changed.txt" "a\nB\nc\nd\n")
    (emrs-dirdiff-test--put a "only-a.txt" "x")
    (emrs-dirdiff-test--put b "onlyb/f1" "x")
    (emrs-dirdiff-test--put b "onlyb/g/f2" "x")
    (emrs-dirdiff-test--put a "kindy" "file")
    (emrs-dirdiff-test--put b "kindy/inside" "dir")
    (emrs-dirdiff-test--put a "deep/er/n.txt" "1\n")
    (emrs-dirdiff-test--put b "deep/er/n.txt" "2\n")
    (cons a b)))

(defun emrs-dirdiff-test--wait-done (buffer &optional seconds)
  "Wait up to SECONDS (default 20) until the comparison in BUFFER ended
and the buffer was redrawn.  Return its state.
The test buffers are not shown in a window, so their throttled redraws
are skipped; this redraws as showing the buffer would."
  (emrs-dirdiff-test--wait
   (lambda () (and (memq (buffer-local-value 'emrs-dirdiff--state buffer)
                         '(done stopped failed))
                   (null (buffer-local-value 'emrs-dirdiff--rescan-queue buffer))
                   (not (buffer-local-value 'emrs-dirdiff--stream buffer))
                   (not (buffer-local-value 'emrs-dirdiff--redraw-timer buffer))))
   (or seconds 20))
  (with-current-buffer buffer
    (when emrs-dirdiff--dirty
      (emrs-dirdiff--redraw)))
  (buffer-local-value 'emrs-dirdiff--state buffer))

(defun emrs-dirdiff-test--body (buffer)
  "The lines of BUFFER below the header, without trailing whitespace."
  (with-current-buffer buffer
    (emrs-dirdiff--redraw)
    (let ((lines (split-string (buffer-substring-no-properties (point-min) (point-max)) "\n")))
      (mapcar #'string-trim-right (butlast (nthcdr 3 lines))))))

(defun emrs-dirdiff-test--header (buffer)
  "The second header line of BUFFER."
  (with-current-buffer buffer
    (save-excursion
      (goto-char (point-min))
      (forward-line 1)
      (buffer-substring-no-properties (point) (line-end-position)))))

(defun emrs-dirdiff-test--goto (path)
  "Move point to the line of PATH."
  (goto-char (point-min))
  (while (and (not (equal (get-text-property (point) 'emrs-dirdiff-path) path))
              (zerop (forward-line 1))))
  (should (equal (get-text-property (point) 'emrs-dirdiff-path) path)))

(defmacro emrs-dirdiff-test--with-fixture (vars &rest body)
  "Bind VARS (ROOT A B BUFFER) to a fixture comparison and run BODY.
The comparison has finished when BODY runs; everything is cleaned up."
  (declare (indent 1))
  (pcase-let ((`(,root ,a ,b ,buffer) vars))
    `(let* ((,root (make-temp-file "emrs-dirdiff-fx" t))
            (dirs (emrs-dirdiff-test--fixture ,root))
            (,a (car dirs))
            (,b (cdr dirs))
            (,buffer nil))
       (ignore ,a ,b)
       (unwind-protect
           (progn
             (setq ,buffer (emrs-dirdiff--open ,a ,b))
             (should (eq (emrs-dirdiff-test--wait-done ,buffer) 'done))
             ,@body)
         (when (buffer-live-p ,buffer) (kill-buffer ,buffer))
         (delete-directory ,root t)))))

(defconst emrs-dirdiff-test--tree
  '("M    changed.txt            6 → 8         +2 −1"
    "M  ▾ deep/                  1 changed"
    "M    ▾ er/                  1 changed"
    "M        n.txt              2 → 2         +1 −1"
    "T    kindy                  kind differs (A: file)"
    "A    only-a.txt             1"
    "B    onlyb/                 2 files")
  "The tree view of the fixture.")

(ert-deftest emrs-dirdiff-test-model-and-tree ()
  "A comparison fills the model and renders the tree view."
  (emrs-dirdiff-test--with-fixture (_root _a _b buffer)
    (with-current-buffer buffer
      (should (string-match-p "\\`\\*dirdiff: a ↔ b\\*" (buffer-name)))
      (should (derived-mode-p 'emrs-dirdiff-mode))
      (let ((status (lambda (path) (plist-get (gethash path emrs-dirdiff--items) :status))))
        (should (equal (funcall status "changed.txt") "changed"))
        (should (equal (funcall status "deep/er/n.txt") "changed"))
        (should (equal (funcall status "only-a.txt") "only-a"))
        (should (equal (funcall status "onlyb") "only-b"))
        (should (equal (funcall status "kindy") "kind"))
        (should (eql (plist-get (gethash "onlyb" emrs-dirdiff--items) :files) 2))
        (should (= (hash-table-count emrs-dirdiff--items) 5)))
      (should (eql (gethash "" emrs-dirdiff--done) 3))
      (should (eql (gethash "deep" emrs-dirdiff--done) 1))
      (should (eql (gethash "deep/er" emrs-dirdiff--done) 1))
      (should (eql (gethash "sub" emrs-dirdiff--done) 1))
      (should (eq (emrs-dirdiff--status "deep") 'changed))
      (should (eq (emrs-dirdiff--status "sub") 'same))
      ;; root 7, deep 1, deep/er 2, sub 1; onlyb's contents are counted apart
      (should (eql (plist-get emrs-dirdiff--summary :files) 11))
      (should (string-match-p "\\` content · ignore files on · 11 files in [0-9.]+ s\\'"
                              mode-line-process))
      (should (equal (emrs-dirdiff-test--header buffer)
                     "2 changed · 1 only in A · 1 only in B · 1 kind differs · 3 same (hidden)"))
      (should (equal (emrs-dirdiff-test--body buffer) emrs-dirdiff-test--tree))
      ;; Every line carries its path, also after a redraw.
      (emrs-dirdiff-test--goto "deep/er/n.txt")
      (should (equal (plist-get (emrs-dirdiff--entry-at-point) :status) 'changed))
      (should (equal (emrs-dirdiff--file "deep/er/n.txt" 'b)
                     (expand-file-name "deep/er/n.txt" emrs-dirdiff--b))))))

(ert-deftest emrs-dirdiff-test-fold-and-same ()
  "TAB folds a directory; s shows identical entries after :same answers."
  (emrs-dirdiff-test--with-fixture (_root _a _b buffer)
    (with-current-buffer buffer
      (emrs-dirdiff-test--goto "deep")
      (emrs-dirdiff-toggle-fold)
      (should (equal (emrs-dirdiff--path-at-point) "deep"))
      (should (equal (emrs-dirdiff-test--body buffer)
                     '("M    changed.txt            6 → 8         +2 −1"
                       "M  ▸ deep/                  1 changed"
                       "T    kindy                  kind differs (A: file)"
                       "A    only-a.txt             1"
                       "B    onlyb/                 2 files")))
      (emrs-dirdiff-toggle-fold)
      (should (equal (emrs-dirdiff-test--body buffer) emrs-dirdiff-test--tree))
      ;; The fold state survives a comparison.
      (emrs-dirdiff-test--goto "deep/er")
      (emrs-dirdiff-toggle-fold)
      (emrs-dirdiff-rescan)
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should (equal (emrs-dirdiff--path-at-point) "deep/er"))
      (should (equal (nth 2 (emrs-dirdiff-test--body buffer))
                     "M    ▸ er/                  1 changed"))
      (emrs-dirdiff-toggle-fold)
      (emrs-dirdiff-toggle-same)
      (should (emrs-dirdiff-test--wait
               (lambda ()
                 (and (eq (car (gethash "" emrs-dirdiff--same)) 'done)
                      (eq (car (gethash "deep/er" emrs-dirdiff--same)) 'done)))))
      (should (equal (emrs-dirdiff-test--body buffer)
                     '("M    changed.txt            6 → 8         +2 −1"
                       "M  ▾ deep/                  1 changed"
                       "M    ▾ er/                  1 changed"
                       "M        n.txt              2 → 2         +1 −1"
                       "         same3              1"
                       "T    kindy                  kind differs (A: file)"
                       "A    only-a.txt             1"
                       "B    onlyb/                 2 files"
                       "     same.txt               5"
                       "   ▸ sub/                   1 same")))
      (should (string-suffix-p "3 same (shown)" (emrs-dirdiff-test--header buffer)))
      (emrs-dirdiff-toggle-same)
      (should (equal (emrs-dirdiff-test--body buffer) emrs-dirdiff-test--tree)))))

(ert-deftest emrs-dirdiff-test-subtree-rescan ()
  "g with a prefix on a directory compares only that subtree."
  (emrs-dirdiff-test--with-fixture (_root _a b buffer)
    ;; n.txt becomes identical; same.txt changes, outside the subtree.
    (emrs-dirdiff-test--put b "deep/er/n.txt" "1\n")
    (emrs-dirdiff-test--put b "same.txt" "different\n")
    (with-current-buffer buffer
      (let ((summary emrs-dirdiff--summary)
            (started emrs-dirdiff--started)
            (ended emrs-dirdiff--ended))
        (emrs-dirdiff-test--goto "deep")
        (emrs-dirdiff-rescan '(4))
        (should (string-prefix-p "Comparing deep…" (emrs-dirdiff-test--header buffer)))
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
        ;; The totals and time of the whole comparison stay.
        (should (eq emrs-dirdiff--summary summary))
        (should (eql emrs-dirdiff--started started))
        (should (eql emrs-dirdiff--ended ended))
        (should (string-match-p " · 11 files in [0-9.]+ s\\'" mode-line-process))
        (should-not emrs-dirdiff--rescan))
      (should-not (gethash "deep/er/n.txt" emrs-dirdiff--items))
      (should-not (gethash "same.txt" emrs-dirdiff--items))
      (should (gethash "changed.txt" emrs-dirdiff--items))
      (should (eql (gethash "deep/er" emrs-dirdiff--done) 2))
      (should (eql (gethash "deep" emrs-dirdiff--done) 2))
      (should (eql (gethash "" emrs-dirdiff--done) 4))
      (should (equal (emrs-dirdiff-test--header buffer)
                     "1 changed · 1 only in A · 1 only in B · 1 kind differs · 4 same (hidden)"))
      (should (equal (emrs-dirdiff-test--body buffer)
                     '("M    changed.txt            6 → 8         +2 −1"
                       "T    kindy                  kind differs (A: file)"
                       "A    only-a.txt             1"
                       "B    onlyb/                 2 files")))
      ;; Only directories present on both sides can be rescanned.
      (emrs-dirdiff-test--goto "onlyb")
      (should-error (emrs-dirdiff-rescan '(4)) :type 'user-error))))

(ert-deftest emrs-dirdiff-test-validation ()
  "Bad directory pairs are refused before anything starts."
  (let* ((root (make-temp-file "emrs-dirdiff-val" t))
         (a (expand-file-name "a" root))
         (b (expand-file-name "b" root))
         (file (expand-file-name "file" root)))
    (unwind-protect
        (progn
          (make-directory (expand-file-name "inner" a) t)
          (make-directory b)
          (emrs-dirdiff-test--put root "file" "x")
          (let ((check (lambda (x y regexp)
                         (let ((err (should-error (emrs-dirdiff--open x y)
                                                  :type 'user-error)))
                           (should (string-match-p regexp (cadr err)))))))
            (funcall check a file "Not a directory")
            (funcall check (expand-file-name "missing" root) b "Not a directory")
            (funcall check "/ssh:nohost.invalid:/tmp" b "ztree-diff")
            (funcall check a (concat a "/") "same directory")
            (funcall check a (expand-file-name "inner" a) "inside")
            (funcall check (expand-file-name "inner" a) a "inside"))
          (should (equal (emrs-dirdiff--check-dirs a (concat b "/."))
                         (cons (file-name-as-directory (file-truename a))
                               (file-name-as-directory (file-truename b))))))
      (delete-directory root t))))

(ert-deftest emrs-dirdiff-test-kill-stops-instance ()
  "Killing the buffer stops its instance; the same pair reuses the buffer."
  (let* ((root (make-temp-file "emrs-dirdiff-kill" t))
         (dirs (emrs-dirdiff-test--fixture root))
         (buffer (emrs-dirdiff--open (car dirs) (cdr dirs))))
    (unwind-protect
        (let ((instance (buffer-local-value 'emrs-dirdiff--instance buffer)))
          (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
          (should (eq (emrs-dirdiff--open (car dirs) (cdr dirs)) buffer))
          (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
          (should (eq (emrs-instance-state instance) 'running))
          (kill-buffer buffer)
          (should (memq (emrs-instance-state instance) '(stopping stopped)))
          (should (emrs-dirdiff-test--wait
                   (lambda () (eq (emrs-instance-state instance) 'stopped)))))
      (when (buffer-live-p buffer) (kill-buffer buffer))
      (delete-directory root t))))

(ert-deftest emrs-dirdiff-test-start-failure-shown ()
  "A failing instance shows its error in the header; g starts a new one."
  (let* ((root (make-temp-file "emrs-dirdiff-fail" t))
         (dirs (emrs-dirdiff-test--fixture root))
         (buffer (emrs-dirdiff--open (car dirs) (cdr dirs))))
    (unwind-protect
        (with-current-buffer buffer
          (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
          (let ((old emrs-dirdiff--instance))
            ;; Make the next start fail: B no longer exists.
            (emrs-dirdiff--stop old)
            (should (emrs-dirdiff-test--wait
                     (lambda () (eq (emrs-instance-state old) 'stopped))))
            (rename-file (cdr dirs) (concat (directory-file-name (cdr dirs)) "-moved"))
            (emrs-dirdiff-rescan)
            (should (eq (emrs-dirdiff-test--wait-done buffer) 'failed))
            (should (emrs-dirdiff-test--wait (lambda () emrs-dirdiff--instance-error)))
            (emrs-dirdiff--redraw)
            (should (string-prefix-p "Error: " (emrs-dirdiff-test--header buffer)))
            (rename-file (concat (directory-file-name (cdr dirs)) "-moved") (cdr dirs))
            (emrs-dirdiff-rescan)
            (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
            (should-not emrs-dirdiff--instance-error)
            (should-not (eq emrs-dirdiff--instance old))))
      (when (buffer-live-p buffer) (kill-buffer buffer))
      (delete-directory root t))))

(ert-deftest emrs-dirdiff-test-stop ()
  "C-c C-k stops a running comparison and the header says so."
  (let* ((root (make-temp-file "emrs-dirdiff-stop" t))
         (dirs (emrs-dirdiff-test--fixture root))
         (buffer (emrs-dirdiff--open (car dirs) (cdr dirs))))
    (unwind-protect
        (with-current-buffer buffer
          (should (eq emrs-dirdiff--state 'running))
          (emrs-dirdiff-stop)
          (should (eq emrs-dirdiff--state 'stopped))
          (should (string-prefix-p "Stopped after" (emrs-dirdiff-test--header buffer))))
      (when (buffer-live-p buffer) (kill-buffer buffer))
      (delete-directory root t))))

(ert-deftest emrs-dirdiff-test-dired-marked ()
  "emrs-dirdiff-dired compares the two directories marked in dired."
  (let* ((root (make-temp-file "emrs-dirdiff-dired" t))
         (dirs (emrs-dirdiff-test--fixture root))
         (dired (dired-noselect root))
         (buffer nil))
    (unwind-protect
        (save-window-excursion
          (with-current-buffer dired
            (dired-goto-file (car dirs))
            (dired-mark 1)
            (dired-goto-file (cdr dirs))
            (dired-mark 1)
            (emrs-dirdiff-dired)
            (setq buffer (window-buffer (selected-window))))
          (with-current-buffer buffer
            (should (derived-mode-p 'emrs-dirdiff-mode))
            (should (equal emrs-dirdiff--a (file-name-as-directory (file-truename (car dirs)))))
            (should (equal emrs-dirdiff--b (file-name-as-directory (file-truename (cdr dirs))))))
          (should (eq (emrs-dirdiff-test--wait-done buffer) 'done)))
      (when (buffer-live-p buffer) (kill-buffer buffer))
      (kill-buffer dired)
      (delete-directory root t))))

;;;; Section view, navigation, filters, opening and settings

(defconst emrs-dirdiff-test--sections
  '("▾ Changed (2)"
    "    changed.txt                 6 → 8         +2 −1"
    "    deep/er/n.txt               2 → 2         +1 −1"
    ""
    "▾ Only in A (1)"
    "    only-a.txt                  1"
    ""
    "▾ Only in B (1)"
    "    onlyb/                      2 files"
    ""
    "▾ Kind differs (1)"
    "    kindy                       kind differs (A: file)"
    ""
    "▸ Same (3)")
  "The section view of the fixture.")

(defun emrs-dirdiff-test--wait-same (buffer)
  "Wait until BUFFER has fetched `:same' for every finished directory."
  (emrs-dirdiff-test--wait
   (lambda ()
     (with-current-buffer buffer
       (let ((all t))
         (maphash (lambda (dir _)
                    (unless (eq (car (gethash dir emrs-dirdiff--same)) 'done)
                      (setq all nil)))
                  emrs-dirdiff--done)
         all)))))

(defun emrs-dirdiff-test--goto-section (section)
  "Move point to the header of SECTION."
  (goto-char (point-min))
  (while (and (not (eq (get-text-property (point) 'emrs-dirdiff-section) section))
              (zerop (forward-line 1))))
  (should (eq (get-text-property (point) 'emrs-dirdiff-section) section)))

(defun emrs-dirdiff-test--paths (buffer)
  "The paths of the entry lines of BUFFER, in order."
  (with-current-buffer buffer
    (emrs-dirdiff--redraw)
    (let (paths)
      (save-excursion
        (goto-char (point-min))
        (while (not (eobp))
          (when-let* ((path (emrs-dirdiff--path-at-point)))
            (push path paths))
          (forward-line 1)))
      (nreverse paths))))

(defun emrs-dirdiff-test--visit-all (command)
  "Run COMMAND from the top of the buffer until it fails; return the lines it
visited, as paths or section symbols."
  (goto-char (point-min))
  (let (seen)
    (while (condition-case nil
               (progn (funcall command) t)
             (user-error nil))
      (push (or (emrs-dirdiff--section-at-point) (emrs-dirdiff--path-at-point)) seen))
    (nreverse seen)))

(ert-deftest emrs-dirdiff-test-fold-all ()
  "S-TAB folds every directory or section, and unfolds them again."
  (emrs-dirdiff-test--with-fixture (_root _a _b buffer)
    (with-current-buffer buffer
      (emrs-dirdiff-test--goto "deep/er/n.txt")
      (emrs-dirdiff-toggle-fold-all)
      (should (equal (emrs-dirdiff-test--body buffer)
                     '("M    changed.txt            6 → 8         +2 −1"
                       "M  ▸ deep/                  1 changed"
                       "T    kindy                  kind differs (A: file)"
                       "A    only-a.txt             1"
                       "B    onlyb/                 2 files")))
      ;; Point moves to a line that is still shown.
      (should (emrs-dirdiff--path-at-point))
      ;; A directory unfolded inside a folded one is not shown, so the next
      ;; S-TAB still unfolds everything.
      (emrs-dirdiff-test--goto "deep")
      (emrs-dirdiff-toggle-fold)
      (emrs-dirdiff-test--goto "deep/er")
      (emrs-dirdiff-toggle-fold)
      (emrs-dirdiff-test--goto "deep")
      (emrs-dirdiff-toggle-fold)
      (should (equal (gethash "deep/er" emrs-dirdiff--folds) 'open))
      (emrs-dirdiff-toggle-fold-all)
      (should (equal (emrs-dirdiff-test--body buffer) emrs-dirdiff-test--tree))
      ;; Something is unfolded now, so S-TAB folds again.
      (emrs-dirdiff-toggle-fold-all)
      (should (equal (nth 1 (emrs-dirdiff-test--body buffer))
                     "M  ▸ deep/                  1 changed"))
      (emrs-dirdiff-toggle-fold-all)
      (should (equal (emrs-dirdiff-test--body buffer) emrs-dirdiff-test--tree))
      ;; In the section view it applies to the sections.
      (emrs-dirdiff-toggle-view)
      (emrs-dirdiff-toggle-fold-all)
      (should (seq-every-p (lambda (line) (or (equal line "") (string-prefix-p "▸ " line)))
                           (emrs-dirdiff-test--body buffer)))
      (emrs-dirdiff-toggle-fold-all)
      (should (seq-every-p #'emrs-dirdiff--section-open-p
                           (mapcar #'car emrs-dirdiff--sections))))))

(ert-deftest emrs-dirdiff-test-section-view ()
  "The section view renders sections in order; v keeps point; TAB folds."
  (emrs-dirdiff-test--with-fixture (_root _a _b buffer)
    (with-current-buffer buffer
      (emrs-dirdiff-toggle-view)
      (should (eq emrs-dirdiff--view 'sections))
      (should (equal (emrs-dirdiff-test--body buffer) emrs-dirdiff-test--sections))
      ;; Point stays on the same path across the toggle.
      (emrs-dirdiff-test--goto "deep/er/n.txt")
      (emrs-dirdiff-toggle-view)
      (should (eq emrs-dirdiff--view 'tree))
      (should (equal (emrs-dirdiff--path-at-point) "deep/er/n.txt"))
      (emrs-dirdiff-test--goto "kindy")
      (emrs-dirdiff-toggle-view)
      (should (equal (emrs-dirdiff--path-at-point) "kindy"))
      ;; A directory the section view does not list: point lands on an entry.
      (emrs-dirdiff-toggle-view)
      (emrs-dirdiff-test--goto "deep")
      (emrs-dirdiff-toggle-view)
      (should (emrs-dirdiff--path-at-point))
      ;; TAB folds a section; the state survives a redraw and a comparison.
      (emrs-dirdiff-test--goto-section 'changed)
      (emrs-dirdiff-toggle-fold)
      (should (eq (emrs-dirdiff--section-at-point) 'changed))
      (should (equal (nth 0 (emrs-dirdiff-test--body buffer)) "▸ Changed (2)"))
      (should (equal (nth 1 (emrs-dirdiff-test--body buffer)) ""))
      (emrs-dirdiff-rescan)
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should (eq (emrs-dirdiff--section-at-point) 'changed))
      (should (equal (nth 0 (emrs-dirdiff-test--body buffer)) "▸ Changed (2)"))
      (emrs-dirdiff-toggle-fold)
      (should (equal (emrs-dirdiff-test--body buffer) emrs-dirdiff-test--sections))
      ;; TAB on an entry does nothing useful.
      (emrs-dirdiff-test--goto "only-a.txt")
      (should-error (emrs-dirdiff-toggle-fold) :type 'user-error)
      ;; Unfolding Same lists the identical files after the :same replies.
      (emrs-dirdiff-test--goto-section 'same)
      (emrs-dirdiff-toggle-fold)
      (should (emrs-dirdiff-test--wait-same buffer))
      (should (equal (nthcdr 13 (emrs-dirdiff-test--body buffer))
                     '("▾ Same (3)"
                       "    deep/er/same3               1"
                       "    same.txt                    5"
                       "    sub/same2                   1")))
      (should (string-suffix-p "3 same (shown)" (emrs-dirdiff-test--header buffer)))
      (emrs-dirdiff-toggle-fold)
      (should (equal (emrs-dirdiff-test--body buffer) emrs-dirdiff-test--sections)))))

(ert-deftest emrs-dirdiff-test-section-view-while-running ()
  "Sections fill as items arrive: a render while the comparison runs shows
the sections found so far.
The items below deep, the root's `done' item, the summary and the end of
the stream are held back until the partial render has been checked."
  (let* ((root (make-temp-file "emrs-dirdiff-run" t))
         (dirs (emrs-dirdiff-test--fixture root))
         (buffer nil)
         (add (symbol-function 'emrs-dirdiff--model-add))
         (on-end (symbol-function 'emrs-dirdiff--on-end))
         (held nil)
         (end nil))
    (unwind-protect
        (progn
          (cl-letf (((symbol-function 'emrs-dirdiff--model-add)
                     (lambda (item)
                       (let ((path (plist-get item :path)))
                         (if (or (plist-get item :summary)
                                 (equal path "")
                                 (string-prefix-p "deep" path))
                             (push item held)
                           (funcall add item)))))
                    ((symbol-function 'emrs-dirdiff--on-end)
                     (lambda (status err) (setq end (list status err)))))
            (let ((emrs-dirdiff-default-view 'sections))
              (setq buffer (emrs-dirdiff--open (car dirs) (cdr dirs))))
            (should (eq (buffer-local-value 'emrs-dirdiff--view buffer) 'sections))
            (should (emrs-dirdiff-test--wait (lambda () end)))
            (should (eq (buffer-local-value 'emrs-dirdiff--state buffer) 'running))
            (should (equal (emrs-dirdiff-test--body buffer)
                           '("▾ Changed (1)"
                             "    changed.txt                 6 → 8         +2 −1"
                             ""
                             "▾ Only in A (1)"
                             "    only-a.txt                  1"
                             ""
                             "▾ Only in B (1)"
                             "    onlyb/                      2 files"
                             ""
                             "▾ Kind differs (1)"
                             "    kindy                       kind differs (A: file)")))
            (should (string-prefix-p "Comparing… 4 differences so far"
                                     (emrs-dirdiff-test--header buffer))))
          (with-current-buffer buffer
            (dolist (item (nreverse held))
              (funcall add item))
            (funcall on-end (car end) (cadr end)))
          (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
          (should (equal (emrs-dirdiff-test--body buffer) emrs-dirdiff-test--sections)))
      (when (buffer-live-p buffer) (kill-buffer buffer))
      (delete-directory root t))))

(defun emrs-dirdiff-test--stops-mid-stream (stop)
  "Open a comparison, call STOP with its buffer while it runs, and check
that the instance stops, the stream is cancelled and no timer is left."
  (let* ((root (make-temp-file "emrs-dirdiff-mid" t))
         (dirs (emrs-dirdiff-test--fixture root))
         (buffer (emrs-dirdiff--open (car dirs) (cdr dirs))))
    (unwind-protect
        (let ((instance (buffer-local-value 'emrs-dirdiff--instance buffer))
              (call (buffer-local-value 'emrs-dirdiff--stream buffer))
              (tick (buffer-local-value 'emrs-dirdiff--tick-timer buffer))
              (redraw (with-current-buffer buffer
                        (emrs-dirdiff--schedule-redraw)
                        emrs-dirdiff--redraw-timer)))
          (should (eq (buffer-local-value 'emrs-dirdiff--state buffer) 'running))
          (should (and call tick redraw))
          (funcall stop buffer)
          (should-not (memq tick timer-list))
          (should-not (memq redraw timer-list))
          (should (emrs-call-done call))
          (should (memq (emrs-instance-state instance) '(stopping stopped)))
          (should (emrs-dirdiff-test--wait
                   (lambda () (eq (emrs-instance-state instance) 'stopped))))
          ;; Nothing fires later for the buffer.
          (should-not (cl-some (lambda (timer) (memq buffer (timer--args timer)))
                               timer-list)))
      (when (buffer-live-p buffer) (kill-buffer buffer))
      (delete-directory root t))))

(ert-deftest emrs-dirdiff-test-kill-mid-stream ()
  "Killing the buffer while it compares stops the instance and its timers."
  (emrs-dirdiff-test--stops-mid-stream #'kill-buffer))

(ert-deftest emrs-dirdiff-test-change-major-mode-stops ()
  "Changing the major mode stops the instance and its timers, as killing does."
  (emrs-dirdiff-test--stops-mid-stream
   (lambda (buffer) (with-current-buffer buffer (fundamental-mode)))))

(ert-deftest emrs-dirdiff-test-navigation ()
  "n, p, N, P and ^ move between differences in both views."
  (emrs-dirdiff-test--with-fixture (_root _a _b buffer)
    (with-current-buffer buffer
      (emrs-dirdiff--redraw)
      (should (equal (emrs-dirdiff-test--visit-all #'emrs-dirdiff-next-difference)
                     '("changed.txt" "deep" "deep/er" "deep/er/n.txt" "kindy" "only-a.txt" "onlyb")))
      (should (equal (emrs-dirdiff-test--visit-all #'emrs-dirdiff-next-group)
                     '("deep" "deep/er")))
      (goto-char (point-max))
      (let (seen)
        (while (condition-case nil
                   (progn (emrs-dirdiff-previous-difference) t)
                 (user-error nil))
          (push (emrs-dirdiff--path-at-point) seen))
        (should (equal seen '("changed.txt" "deep" "deep/er" "deep/er/n.txt" "kindy"
                              "only-a.txt" "onlyb"))))
      (emrs-dirdiff-test--goto "onlyb")
      (emrs-dirdiff-previous-group)
      (should (equal (emrs-dirdiff--path-at-point) "deep/er"))
      (emrs-dirdiff-previous-group)
      (should (equal (emrs-dirdiff--path-at-point) "deep"))
      (should-error (emrs-dirdiff-previous-group) :type 'user-error)
      (should (equal (emrs-dirdiff--path-at-point) "deep"))
      ;; ^
      (emrs-dirdiff-test--goto "deep/er/n.txt")
      (emrs-dirdiff-up)
      (should (equal (emrs-dirdiff--path-at-point) "deep/er"))
      (emrs-dirdiff-up)
      (should (equal (emrs-dirdiff--path-at-point) "deep"))
      (should-error (emrs-dirdiff-up) :type 'user-error)
      ;; Identical entries are not differences.
      (emrs-dirdiff-toggle-same)
      (should (emrs-dirdiff-test--wait
               (lambda () (eq (car (gethash "" emrs-dirdiff--same)) 'done))))
      (emrs-dirdiff--redraw)
      (should (member "same.txt" (emrs-dirdiff-test--paths buffer)))
      (should (equal (emrs-dirdiff-test--visit-all #'emrs-dirdiff-next-difference)
                     '("changed.txt" "deep" "deep/er" "deep/er/n.txt" "kindy" "only-a.txt" "onlyb")))
      (emrs-dirdiff-toggle-same)
      ;; Section view
      (emrs-dirdiff-toggle-view)
      (should (equal (emrs-dirdiff-test--visit-all #'emrs-dirdiff-next-difference)
                     '("changed.txt" "deep/er/n.txt" "only-a.txt" "onlyb" "kindy")))
      (should (equal (emrs-dirdiff-test--visit-all #'emrs-dirdiff-next-group)
                     '(changed only-a only-b kind same)))
      (goto-char (point-max))
      (emrs-dirdiff-previous-group)
      (should (eq (emrs-dirdiff--section-at-point) 'same))
      (emrs-dirdiff-previous-group)
      (should (eq (emrs-dirdiff--section-at-point) 'kind))
      (emrs-dirdiff-previous-group)
      (should (eq (emrs-dirdiff--section-at-point) 'only-b))
      (emrs-dirdiff-previous-difference)
      (should (equal (emrs-dirdiff--path-at-point) "only-a.txt"))
      (emrs-dirdiff-test--goto "only-a.txt")
      (should-error (emrs-dirdiff-up) :type 'user-error))))

(ert-deftest emrs-dirdiff-test-filters ()
  "/ and f filter both views, the header names the filters, clearing restores."
  (emrs-dirdiff-test--with-fixture (_root a _b buffer)
    (emrs-dirdiff-test--put a "ReadMe.md" "x")
    (with-current-buffer buffer
      (emrs-dirdiff-rescan)
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (let ((all (emrs-dirdiff-test--paths buffer))
            (counts "2 changed · 2 only in A · 1 only in B · 1 kind differs · 3 same (hidden)"))
        (should (equal all '("ReadMe.md" "changed.txt" "deep" "deep/er" "deep/er/n.txt"
                             "kindy" "only-a.txt" "onlyb")))
        (should (equal (emrs-dirdiff-test--header buffer) counts))
        ;; Name filter, case-insensitive for lowercase input.
        (emrs-dirdiff-filter-name "n.tx")
        (should (equal (emrs-dirdiff-test--paths buffer) '("deep" "deep/er" "deep/er/n.txt")))
        (should (equal (emrs-dirdiff-test--header buffer)
                       (concat counts "   filter: \"n.tx\"")))
        (emrs-dirdiff-filter-name "readme")
        (should (equal (emrs-dirdiff-test--paths buffer) '("ReadMe.md")))
        (emrs-dirdiff-filter-name "README")
        (should (equal (emrs-dirdiff-test--paths buffer) nil))
        (emrs-dirdiff-filter-name "ReadMe")
        (should (equal (emrs-dirdiff-test--paths buffer) '("ReadMe.md")))
        (emrs-dirdiff-filter-name "")
        (should (equal (emrs-dirdiff-test--paths buffer) all))
        (should (equal (emrs-dirdiff-test--header buffer) counts))
        ;; Status filter cycles all -> changed -> only A -> only B -> all.
        (emrs-dirdiff-cycle-status-filter)
        (should (equal (emrs-dirdiff-test--paths buffer)
                       '("changed.txt" "deep" "deep/er" "deep/er/n.txt")))
        (should (string-suffix-p "   filter: only changed" (emrs-dirdiff-test--header buffer)))
        (emrs-dirdiff-cycle-status-filter)
        (should (equal (emrs-dirdiff-test--paths buffer) '("ReadMe.md" "only-a.txt")))
        (emrs-dirdiff-cycle-status-filter)
        (should (equal (emrs-dirdiff-test--paths buffer) '("onlyb")))
        (should (string-suffix-p "   filter: only in B" (emrs-dirdiff-test--header buffer)))
        ;; Both filters, in the section view.
        (emrs-dirdiff-cycle-status-filter)
        (should (equal (emrs-dirdiff-test--paths buffer) all))
        (emrs-dirdiff-toggle-view)
        (emrs-dirdiff-cycle-status-filter)
        (emrs-dirdiff-filter-name "n")
        (should (equal (emrs-dirdiff-test--body buffer)
                       '("▾ Changed (2)"
                         "    changed.txt                 6 → 8         +2 −1"
                         "    deep/er/n.txt               2 → 2         +1 −1")))
        (should (equal (emrs-dirdiff-test--header buffer)
                       (concat counts "   filter: \"n\" · only changed")))
        (emrs-dirdiff-cycle-status-filter)
        (should (equal (emrs-dirdiff-test--body buffer)
                       '("▾ Only in A (1)"
                         "    only-a.txt                  1")))
        (emrs-dirdiff-cycle-status-filter)
        (emrs-dirdiff-cycle-status-filter)
        (emrs-dirdiff-filter-name "")
        (should (equal (emrs-dirdiff-test--paths buffer)
                       '("changed.txt" "deep/er/n.txt" "ReadMe.md" "only-a.txt" "onlyb" "kindy")))
        (should (equal (emrs-dirdiff-test--header buffer) counts))))))

(ert-deftest emrs-dirdiff-test-open-and-visit ()
  "RET, e, o, O and d open the right things; w copies paths."
  (emrs-dirdiff-test--with-fixture (_root a b buffer)
    (let ((created nil))
      (unwind-protect
          (save-window-excursion
            (switch-to-buffer buffer)
            (with-current-buffer buffer
              (dolist (view '(tree sections))
                (setq emrs-dirdiff--view view)
                (emrs-dirdiff--redraw)
                ;; RET on a changed pair: a diff-mode buffer with the hunk.
                (emrs-dirdiff-test--goto "changed.txt")
                (emrs-dirdiff-open)
                (let ((diff (window-buffer (selected-window))))
                  (push diff created)
                  (should (with-current-buffer diff (derived-mode-p 'diff-mode)))
                  (let ((text (with-current-buffer diff (buffer-string))))
                    (should (string-match-p "^-b$" text))
                    (should (string-match-p "^\\+B$" text))
                    (should (string-match-p "^\\+d$" text))))
                (select-window (get-buffer-window buffer))
                ;; RET on a one-sided file visits it.
                (emrs-dirdiff-test--goto "only-a.txt")
                (emrs-dirdiff-open)
                (should (equal (buffer-file-name) (expand-file-name "only-a.txt" a)))
                (push (current-buffer) created)
                (select-window (get-buffer-window buffer))
                ;; o and O
                (emrs-dirdiff-test--goto "changed.txt")
                (emrs-dirdiff-visit-a)
                (should (equal (buffer-file-name) (expand-file-name "changed.txt" a)))
                (push (current-buffer) created)
                (select-window (get-buffer-window buffer))
                (emrs-dirdiff-visit-b)
                (should (equal (buffer-file-name) (expand-file-name "changed.txt" b)))
                (push (current-buffer) created)
                (select-window (get-buffer-window buffer))
                (emrs-dirdiff-test--goto "only-a.txt")
                (should-error (emrs-dirdiff-visit-b) :type 'user-error)
                (emrs-dirdiff-test--goto "onlyb")
                (should-error (emrs-dirdiff-visit-a) :type 'user-error)
                (emrs-dirdiff-visit-b)
                (should (equal (file-name-as-directory (expand-file-name dired-directory))
                               (expand-file-name "onlyb/" b)))
                (push (current-buffer) created)
                (select-window (get-buffer-window buffer))
                ;; d: Dired at the directory of the entry, point on it.
                (emrs-dirdiff-test--goto "deep/er/n.txt")
                (emrs-dirdiff-dired-entry)
                (should (equal (file-name-as-directory (expand-file-name dired-directory)) (expand-file-name "deep/er/" a)))
                (should (equal (dired-get-filename) (expand-file-name "deep/er/n.txt" a)))
                (push (current-buffer) created)
                (select-window (get-buffer-window buffer))
                (emrs-dirdiff-test--goto "onlyb")
                (emrs-dirdiff-dired-entry)
                (should (equal (file-name-as-directory (expand-file-name dired-directory)) (file-name-as-directory b)))
                (should (equal (directory-file-name (dired-get-filename))
                               (expand-file-name "onlyb" b)))
                (push (current-buffer) created)
                (select-window (get-buffer-window buffer))
                ;; RET on a kind difference does nothing useful.
                (emrs-dirdiff-test--goto "kindy")
                (should-error (emrs-dirdiff-open) :type 'user-error)
                (should-error (emrs-dirdiff-ediff) :type 'user-error)
                ;; e: ediff-files with the pair.
                (emrs-dirdiff-test--goto "deep/er/n.txt")
                (let (args)
                  (cl-letf (((symbol-function 'ediff-files)
                             (lambda (x y &rest _) (setq args (list x y)))))
                    (emrs-dirdiff-ediff))
                  (should (equal args (list (expand-file-name "deep/er/n.txt" a)
                                            (expand-file-name "deep/er/n.txt" b)))))
                (emrs-dirdiff-test--goto "only-a.txt")
                (should-error (emrs-dirdiff-ediff) :type 'user-error)
                ;; w
                (emrs-dirdiff-test--goto "deep/er/n.txt")
                (emrs-dirdiff-copy-path)
                (should (equal (car kill-ring) "deep/er/n.txt"))
                (emrs-dirdiff-copy-path '(4))
                (should (equal (car kill-ring) (expand-file-name "deep/er/n.txt" a)))
                (emrs-dirdiff-test--goto "onlyb")
                (emrs-dirdiff-copy-path '(4))
                (should (equal (car kill-ring) (expand-file-name "onlyb" b))))
              ;; RET in the tree on a directory folds it; in sections on a header.
              (setq emrs-dirdiff--view 'tree)
              (emrs-dirdiff--redraw)
              (emrs-dirdiff-test--goto "deep")
              (emrs-dirdiff-open)
              (should (eq (gethash "deep" emrs-dirdiff--folds) 'closed))
              (emrs-dirdiff-open)
              (should (eq (gethash "deep" emrs-dirdiff--folds) 'open))
              (setq emrs-dirdiff--view 'sections)
              (emrs-dirdiff--redraw)
              (emrs-dirdiff-test--goto-section 'changed)
              (emrs-dirdiff-open)
              (should (eq (gethash 'changed emrs-dirdiff--section-folds) 'closed))
              (goto-char (point-min))
              (should-error (emrs-dirdiff-open) :type 'user-error)))
        (dolist (buf created)
          (when (buffer-live-p buf)
            (with-current-buffer buf (set-buffer-modified-p nil))
            (kill-buffer buf)))))))

(ert-deftest emrs-dirdiff-test-diff-honours-whitespace ()
  "The diff switches carry -w when whitespace is ignored."
  (with-temp-buffer
    (let ((diff-switches "-u"))
      (setq-local emrs-dirdiff--whitespace nil)
      (should (equal (emrs-dirdiff--diff-switches) '("-u")))
      (setq-local emrs-dirdiff--whitespace t)
      (should (equal (emrs-dirdiff--diff-switches) '("-u" "-w"))))))

(defun emrs-dirdiff-test--rescan-wait (buffer)
  "Compare again in BUFFER and wait for the end."
  (with-current-buffer buffer (emrs-dirdiff-rescan))
  (should (eq (emrs-dirdiff-test--wait-done buffer) 'done)))

(ert-deftest emrs-dirdiff-test-comparison-toggles ()
  "c, t, W and i change the setting and rescan with it."
  (emrs-dirdiff-test--with-fixture (_root a b buffer)
    (let ((item (lambda (path) (gethash path (buffer-local-value 'emrs-dirdiff--items buffer)))))
      ;; Content differs, size and time are equal.
      (emrs-dirdiff-test--put a "eq.txt" "aaaa")
      (emrs-dirdiff-test--put b "eq.txt" "bbbb")
      (set-file-times (expand-file-name "eq.txt" a) 1700000000)
      (set-file-times (expand-file-name "eq.txt" b) 1700000000)
      ;; Whitespace-only difference.
      (emrs-dirdiff-test--put a "ws.txt" "a b\n")
      (emrs-dirdiff-test--put b "ws.txt" "a  b\n")
      ;; Ignored on both sides.
      (dolist (dir (list a b))
        (emrs-dirdiff-test--put dir ".ignore" "secret.txt\n"))
      (emrs-dirdiff-test--put a "secret.txt" "s")
      (emrs-dirdiff-test--rescan-wait buffer)
      (should (equal (plist-get (funcall item "eq.txt") :status) "changed"))
      (should (equal (plist-get (funcall item "ws.txt") :status) "changed"))
      (should-not (funcall item "secret.txt"))
      (with-current-buffer buffer
        (emrs-dirdiff-compare-size-time)
        (should (eq emrs-dirdiff--by 'size-time))
        (should (string-match-p "size\\+time" (emrs-dirdiff--mode-line))))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should-not (funcall item "eq.txt"))
      (with-current-buffer buffer
        (emrs-dirdiff-compare-content)
        (should (eq emrs-dirdiff--by 'content)))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should (funcall item "eq.txt"))
      ;; W
      (with-current-buffer buffer (emrs-dirdiff-toggle-whitespace))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should (buffer-local-value 'emrs-dirdiff--whitespace buffer))
      (should-not (funcall item "ws.txt"))
      (should (funcall item "eq.txt"))
      (with-current-buffer buffer (emrs-dirdiff-toggle-whitespace))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should (funcall item "ws.txt"))
      ;; i
      (with-current-buffer buffer (emrs-dirdiff-toggle-ignore-files))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should-not (buffer-local-value 'emrs-dirdiff--ignore-files buffer))
      (should (equal (plist-get (funcall item "secret.txt") :status) "only-a"))
      (with-current-buffer buffer (emrs-dirdiff-toggle-ignore-files))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should-not (funcall item "secret.txt")))))

(ert-deftest emrs-dirdiff-test-swap ()
  "x swaps A and B with a new instance, keeping the view and folds."
  (emrs-dirdiff-test--with-fixture (_root a b buffer)
    (with-current-buffer buffer
      (setq emrs-dirdiff--view 'sections)
      (puthash 'changed 'closed emrs-dirdiff--section-folds)
      (puthash "deep" 'closed emrs-dirdiff--folds)
      (puthash "only-a.txt" t emrs-dirdiff--marks)
      (let ((old emrs-dirdiff--instance))
        (emrs-dirdiff-swap)
        ;; A mark chose a direction too; swapping clears them all.
        (should (= (hash-table-count emrs-dirdiff--marks) 0))
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
        (should-not (eq emrs-dirdiff--instance old))
        (should (emrs-dirdiff-test--wait (lambda () (eq (emrs-instance-state old) 'stopped))))
        (should (equal emrs-dirdiff--a (file-name-as-directory b)))
        (should (equal emrs-dirdiff--b (file-name-as-directory a)))
        (should (string-match-p "\\`\\*dirdiff: b ↔ a\\*" (buffer-name)))
        (should (eq emrs-dirdiff--view 'sections))
        (should (eq (gethash 'changed emrs-dirdiff--section-folds) 'closed))
        (should (eq (gethash "deep" emrs-dirdiff--folds) 'closed))
        (should (equal (plist-get (gethash "only-a.txt" emrs-dirdiff--items) :status) "only-b"))
        (should (equal (plist-get (gethash "onlyb" emrs-dirdiff--items) :status) "only-a"))
        (should (equal (emrs-dirdiff-test--header buffer)
                       "2 changed · 1 only in A · 1 only in B · 1 kind differs · 3 same (hidden)"))
        (should (equal (nth 0 (emrs-dirdiff-test--body buffer)) "▸ Changed (2)"))))))

(defun emrs-dirdiff-test--generate (dir differ)
  "Create 20 × 10 × 100 files below DIR; DIFFER (a predicate on the
file index) selects files with other contents."
  (dotimes (i 20)
    (dotimes (j 10)
      (let ((sub (expand-file-name (format "d%02d/e%d" i j) dir)))
        (make-directory sub t)
        (dotimes (k 100)
          (let ((n (+ (* 1000 i) (* 100 j) k)))
            (write-region (if (funcall differ n) (format "other %d\n" n) (format "file %d\n" n))
                          nil (expand-file-name (format "f%03d" k) sub) nil 'silent)))))))

(defun emrs-dirdiff-test--max-delay ()
  "The allowed timer delay in seconds: EMRS_DIRDIFF_TEST_MAX_DELAY ms, else 50 ms.
CI sets a higher value: shared runners are two to three times slower."
  (let ((ms (getenv "EMRS_DIRDIFF_TEST_MAX_DELAY")))
    (/ (if (and ms (> (string-to-number ms) 0)) (string-to-number ms) 50) 1000.0)))

(ert-deftest emrs-dirdiff-test-responsiveness ()
  "A 10 ms timer is never delayed by more than 50 ms during a comparison.
The buffer is shown, so the throttled redraws run; the tree is compared
three times to measure several of them.  The limit can be raised with
EMRS_DIRDIFF_TEST_MAX_DELAY (milliseconds)."
  (let* ((root (make-temp-file "emrs-dirdiff-big" t))
         (a (expand-file-name "a" root))
         (b (expand-file-name "b" root))
         (limit (emrs-dirdiff-test--max-delay))
         (redraws 0)
         (count-redraw (lambda (&rest _) (cl-incf redraws)))
         (buffer nil) (timer nil) (last nil) (max-delay 0) (ticks 0))
    (unwind-protect
        (save-window-excursion
          (emrs-dirdiff-test--generate a #'ignore)
          ;; Every tenth file differs: 2,000 changed files, all expanded.
          (emrs-dirdiff-test--generate b (lambda (n) (zerop (% n 10))))
          (advice-add 'emrs-dirdiff--redraw :before count-redraw)
          ;; Start with a clean heap, so that a collection owed to the
          ;; tree generation does not land in the measurement.
          (garbage-collect)
          (setq timer (run-at-time 0.01 0.01
                                   (lambda ()
                                     (let ((now (float-time)))
                                       (when last
                                         (setq max-delay (max max-delay (- now last 0.01))))
                                       (cl-incf ticks)
                                       (setq last now)))))
          (setq buffer (emrs-dirdiff--open a b))
          (set-window-buffer (selected-window) buffer)
          (should (get-buffer-window buffer t))
          (should (eq (emrs-dirdiff-test--wait-done buffer 120) 'done))
          (dotimes (_ 2)
            (with-current-buffer buffer (emrs-dirdiff-rescan))
            (should (eq (emrs-dirdiff-test--wait-done buffer 120) 'done)))
          ;; The final redraw runs in the last callback; let the timer
          ;; fire after it, so that its delay is measured too.
          (let ((ticked ticks))
            (emrs-dirdiff-test--wait (lambda () (> ticks (1+ ticked))) 1))
          (cancel-timer timer)
          (setq timer nil)
          (with-current-buffer buffer
            (should (= (aref (emrs-dirdiff--counts-of "") 0) 2000))
            (should-not emrs-dirdiff--dirty)
            (message "responsiveness: %d files in %.2f s (last of 3), %d redraws, %d ticks, max timer delay %.1f ms (limit %.0f ms)"
                     (plist-get emrs-dirdiff--summary :files)
                     (- emrs-dirdiff--ended emrs-dirdiff--started)
                     redraws ticks (* 1000 max-delay) (* 1000 limit)))
          ;; At least the first and last redraw of each comparison.
          (should (>= redraws 6))
          (should (< max-delay limit)))
      (advice-remove 'emrs-dirdiff--redraw count-redraw)
      (when timer (cancel-timer timer))
      (when (buffer-live-p buffer) (kill-buffer buffer))
      (delete-directory root t))))

;;;; Marks and actions

(defvar emrs-dirdiff-test--prompts nil "Prompts shown by stubbed confirmations, newest first.")
(defvar emrs-dirdiff-test--messages nil "Messages shown while stubbed, newest first.")
(defvar emrs-dirdiff-test--warnings nil "Warnings shown while stubbed, newest first.")

(defmacro emrs-dirdiff-test--answering (answer choice &rest body)
  "Run BODY with confirmations answered ANSWER and the side prompt CHOICE.
Prompts, messages and warnings are recorded in the variables above;
`delete-by-moving-to-trash' is nil."
  (declare (indent 2))
  `(let ((emrs-dirdiff-test--prompts nil)
         (emrs-dirdiff-test--messages nil)
         (emrs-dirdiff-test--warnings nil)
         (delete-by-moving-to-trash nil))
     (cl-letf (((symbol-function 'yes-or-no-p)
                (lambda (prompt) (push prompt emrs-dirdiff-test--prompts) ,answer))
               ((symbol-function 'y-or-n-p)
                (lambda (prompt) (push prompt emrs-dirdiff-test--prompts) ,answer))
               ((symbol-function 'read-char-choice)
                (lambda (prompt _chars) (push prompt emrs-dirdiff-test--prompts) ,choice))
               ((symbol-function 'display-warning)
                (lambda (&rest args) (push args emrs-dirdiff-test--warnings)))
               ((symbol-function 'message)
                (lambda (fmt &rest args)
                  (when fmt (push (apply #'format fmt args) emrs-dirdiff-test--messages)))))
       ,@body)))

(defun emrs-dirdiff-test--read (file)
  "The contents of FILE."
  (with-temp-buffer (insert-file-contents file) (buffer-string)))

(ert-deftest emrs-dirdiff-test-marks ()
  "m, u and U mark by path; marks show in both views and survive toggles."
  (emrs-dirdiff-test--with-fixture (_root _a _b buffer)
    (with-current-buffer buffer
      (emrs-dirdiff-test--goto "changed.txt")
      (emrs-dirdiff-mark)
      ;; The mark moves to the next line.
      (should (equal (emrs-dirdiff--path-at-point) "deep"))
      (emrs-dirdiff-test--goto "only-a.txt")
      (emrs-dirdiff-mark)
      (should (equal (emrs-dirdiff--path-at-point) "onlyb"))
      (should (equal (emrs-dirdiff-test--body buffer)
                     '("M*   changed.txt            6 → 8         +2 −1"
                       "M  ▾ deep/                  1 changed"
                       "M    ▾ er/                  1 changed"
                       "M        n.txt              2 → 2         +1 −1"
                       "T    kindy                  kind differs (A: file)"
                       "A*   only-a.txt             1"
                       "B    onlyb/                 2 files")))
      (emrs-dirdiff-toggle-view)
      (let ((lines (emrs-dirdiff-test--body buffer)))
        (should (member "  * changed.txt                 6 → 8         +2 −1" lines))
        (should (member "  * only-a.txt                  1" lines)))
      (emrs-dirdiff-toggle-view)
      (should (= (hash-table-count emrs-dirdiff--marks) 2))
      ;; u unmarks and moves on.
      (emrs-dirdiff-test--goto "changed.txt")
      (emrs-dirdiff-unmark)
      (should (equal (emrs-dirdiff--path-at-point) "deep"))
      (should (= (hash-table-count emrs-dirdiff--marks) 1))
      (emrs-dirdiff-unmark-all)
      (should (= (hash-table-count emrs-dirdiff--marks) 0))
      (should (equal (emrs-dirdiff-test--body buffer) emrs-dirdiff-test--tree))
      ;; The header cannot be marked.
      (goto-char (point-min))
      (should-error (emrs-dirdiff-mark) :type 'user-error)
      (emrs-dirdiff-toggle-view)
      (goto-char (point-min))
      (search-forward "Changed (")
      (should-error (emrs-dirdiff-mark) :type 'user-error))))

(ert-deftest emrs-dirdiff-test-marks-dropped-when-gone ()
  "A rescan drops the marks of paths that disappeared, keeps the others."
  (emrs-dirdiff-test--with-fixture (_root a b buffer)
    (with-current-buffer buffer
      (puthash "changed.txt" t emrs-dirdiff--marks)
      (puthash "only-a.txt" t emrs-dirdiff--marks)
      (emrs-dirdiff-test--put b "changed.txt" (emrs-dirdiff-test--read
                                               (expand-file-name "changed.txt" a)))
      (emrs-dirdiff-rescan)
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should-not (gethash "changed.txt" emrs-dirdiff--marks))
      (should (gethash "only-a.txt" emrs-dirdiff--marks)))))

(ert-deftest emrs-dirdiff-test-copy-a-to-b ()
  "> copies a changed file and an only-A directory; the rescan finds them identical."
  (emrs-dirdiff-test--with-fixture (_root a b buffer)
    (emrs-dirdiff-test--put a "newdir/x/y.txt" "y\n")
    (emrs-dirdiff-test--put a "newdir/z.txt" "z\n")
    (with-current-buffer buffer
      (emrs-dirdiff-rescan)
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      ;; A changed file: one target exists, so the prompt says so.
      (emrs-dirdiff-test--goto "changed.txt")
      (emrs-dirdiff-test--answering t nil
        (emrs-dirdiff-copy-a-to-b)
        (should (equal emrs-dirdiff-test--prompts
                       '("Copy 1 entry A → B: 1 file overwritten:\n  changed.txt (overwrite)\nProceed? ")))
        (should (member "Copy A → B: 1 of 1 done" emrs-dirdiff-test--messages)))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should (equal (emrs-dirdiff-test--read (expand-file-name "changed.txt" b)) "a\nb\nc\n"))
      (should-not (gethash "changed.txt" emrs-dirdiff--items))
      ;; An only-A directory: created in B with its parents.
      (emrs-dirdiff-test--goto "newdir")
      (should (eq (plist-get (emrs-dirdiff--entry-at-point) :status) 'only-a))
      (emrs-dirdiff-test--answering t nil
        (emrs-dirdiff-copy-a-to-b)
        (should (equal emrs-dirdiff-test--prompts
                       '("Copy 1 entry A → B:\n  newdir (new)\nProceed? "))))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should (equal (emrs-dirdiff-test--read (expand-file-name "newdir/x/y.txt" b)) "y\n"))
      (should (equal (emrs-dirdiff-test--read (expand-file-name "newdir/z.txt" b)) "z\n"))
      (should-not (gethash "newdir" emrs-dirdiff--items))
      (should (eql (gethash "newdir" emrs-dirdiff--done) 2))
      (should-not (string-match-p "newdir" (mapconcat #'identity (emrs-dirdiff-test--body buffer) "\n"))))))

(ert-deftest emrs-dirdiff-test-copy-b-to-a ()
  "< copies B to A for marked entries with one question; marks are cleared."
  (emrs-dirdiff-test--with-fixture (_root a b buffer)
    (with-current-buffer buffer
      (puthash "onlyb" t emrs-dirdiff--marks)
      (puthash "changed.txt" t emrs-dirdiff--marks)
      (emrs-dirdiff-test--answering t nil
        (emrs-dirdiff-copy-b-to-a)
        (should (equal emrs-dirdiff-test--prompts
                       '("Copy 2 entries B → A: 1 file overwritten:\n  changed.txt (overwrite)\n  onlyb (new)\nProceed? "))))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should (equal (emrs-dirdiff-test--read (expand-file-name "changed.txt" a)) "a\nB\nc\nd\n"))
      (should (equal (emrs-dirdiff-test--read (expand-file-name "onlyb/g/f2" a)) "x"))
      (should-not (gethash "changed.txt" emrs-dirdiff--items))
      (should-not (gethash "onlyb" emrs-dirdiff--items))
      (should (= (hash-table-count emrs-dirdiff--marks) 0))
      (should (equal (emrs-dirdiff-test--body buffer)
                     '("M  ▾ deep/                  1 changed"
                       "M    ▾ er/                  1 changed"
                       "M        n.txt              2 → 2         +1 −1"
                       "T    kindy                  kind differs (A: file)"
                       "A    only-a.txt             1")))
      (should (file-exists-p b)))))

(ert-deftest emrs-dirdiff-test-copy-kind-replaces ()
  "Copying over a kind difference replaces what is at the target."
  (emrs-dirdiff-test--with-fixture (_root _a b buffer)
    (with-current-buffer buffer
      (emrs-dirdiff-test--goto "kindy")
      (emrs-dirdiff-test--answering t nil
        (emrs-dirdiff-copy-a-to-b)
        (should (equal emrs-dirdiff-test--prompts
                       '("Copy 1 entry A → B: 1 directory replaced (deleted, with 1 file not in the comparison):\n  kindy (replace; 1 file in it not in the comparison)\nProceed? "))))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should (equal (emrs-dirdiff-test--read (expand-file-name "kindy" b)) "file"))
      (should-not (gethash "kindy" emrs-dirdiff--items)))))

(ert-deftest emrs-dirdiff-test-copy-skips-missing-source ()
  "> on an entry only in B is skipped with a message and asks nothing."
  (emrs-dirdiff-test--with-fixture (_root a _b buffer)
    (with-current-buffer buffer
      (emrs-dirdiff-test--goto "onlyb")
      (emrs-dirdiff-test--answering t nil
        (emrs-dirdiff-copy-a-to-b)
        (should-not emrs-dirdiff-test--prompts)
        (should (member "Nothing to copy A → B: onlyb (not in A)" emrs-dirdiff-test--messages)))
      (should-not (file-exists-p (expand-file-name "onlyb" a)))
      (should-not emrs-dirdiff--rescan-queue))))

(ert-deftest emrs-dirdiff-test-copy-declined ()
  "Declining the question does nothing."
  (emrs-dirdiff-test--with-fixture (_root _a b buffer)
    (with-current-buffer buffer
      (emrs-dirdiff-test--goto "changed.txt")
      (emrs-dirdiff-test--answering nil nil
        (emrs-dirdiff-copy-a-to-b)
        (should (= (length emrs-dirdiff-test--prompts) 1)))
      (should (equal (emrs-dirdiff-test--read (expand-file-name "changed.txt" b))
                     "a\nB\nc\nd\n"))
      (should (gethash "changed.txt" emrs-dirdiff--items))
      (should-not emrs-dirdiff--rescan-queue))))

(ert-deftest emrs-dirdiff-test-prompt-lists-ten-paths ()
  "The prompt lists up to ten paths, then the count of the rest."
  (let ((text (emrs-dirdiff--path-list (mapcar #'number-to-string (number-sequence 1 13)))))
    (should (string-suffix-p "  10\n  and 3 more" text))
    (should-not (string-match-p "11" text)))
  (should (equal (emrs-dirdiff--path-list '("a" "b")) "  a\n  b")))

(ert-deftest emrs-dirdiff-test-delete-one-sided ()
  "D on a one-sided file deletes it without asking for a side."
  (emrs-dirdiff-test--with-fixture (_root a _b buffer)
    (with-current-buffer buffer
      (emrs-dirdiff-test--goto "only-a.txt")
      (emrs-dirdiff-test--answering t ?q
        (emrs-dirdiff-delete)
        (should (equal emrs-dirdiff-test--prompts
                       '("Delete 1 entry (1 in A):\n  only-a.txt (A)\nProceed? "))))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should-not (file-exists-p (expand-file-name "only-a.txt" a)))
      (should-not (gethash "only-a.txt" emrs-dirdiff--items))
      (should-not (string-match-p "only-a" (mapconcat #'identity (emrs-dirdiff-test--body buffer) "\n"))))))

(ert-deftest emrs-dirdiff-test-delete-asks-side ()
  "D on an entry on both sides asks which side once and deletes only that."
  (emrs-dirdiff-test--with-fixture (_root a b buffer)
    (with-current-buffer buffer
      (puthash "changed.txt" t emrs-dirdiff--marks)
      (puthash "onlyb" t emrs-dirdiff--marks)
      (emrs-dirdiff-test--answering t ?a
        (emrs-dirdiff-delete)
        (should (= (length emrs-dirdiff-test--prompts) 2))   ; the side, then the confirmation
        (should (equal (car emrs-dirdiff-test--prompts)
                       "Delete 2 entries (1 in A, 1 in B), 1 directory with everything in it:\n  changed.txt (A)\n  onlyb (B)\nProceed? ")))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should-not (file-exists-p (expand-file-name "changed.txt" a)))
      (should (file-exists-p (expand-file-name "changed.txt" b)))
      (should-not (file-exists-p (expand-file-name "onlyb" b)))
      (should (equal (plist-get (gethash "changed.txt" emrs-dirdiff--items) :status) "only-b"))
      (should-not (gethash "onlyb" emrs-dirdiff--items))
      ;; The other side, and both.
      (emrs-dirdiff-test--goto "deep")
      (emrs-dirdiff-test--answering t ?b
        (puthash "deep/er/n.txt" t emrs-dirdiff--marks)
        (emrs-dirdiff-delete))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should (file-exists-p (expand-file-name "deep/er/n.txt" a)))
      (should-not (file-exists-p (expand-file-name "deep/er/n.txt" b)))
      (should (equal (plist-get (gethash "deep/er/n.txt" emrs-dirdiff--items) :status) "only-a"))
      (emrs-dirdiff-test--answering t ?c
        (puthash "deep/er/n.txt" t emrs-dirdiff--marks)
        (emrs-dirdiff-delete))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should-not (file-exists-p (expand-file-name "deep/er/n.txt" a)))
      (should-not (gethash "deep/er/n.txt" emrs-dirdiff--items))
      ;; Quitting the question deletes nothing.
      (puthash "kindy" t emrs-dirdiff--marks)
      (emrs-dirdiff-test--answering t ?q
        (emrs-dirdiff-delete))
      (should (file-exists-p (expand-file-name "kindy" a)))
      (should (file-exists-p (expand-file-name "kindy" b))))))

(ert-deftest emrs-dirdiff-test-failing-action-rescans ()
  "An error part way is shown, what was done stays, everything is rescanned."
  (skip-unless (not (zerop (user-uid))))
  (emrs-dirdiff-test--with-fixture (_root a b buffer)
    (with-current-buffer buffer
      (puthash "changed.txt" t emrs-dirdiff--marks)
      (puthash "only-a.txt" t emrs-dirdiff--marks)
      (unwind-protect
          (progn
            (set-file-modes (concat a "/only-a.txt") #o000)
            (emrs-dirdiff-test--answering t nil
              (emrs-dirdiff-copy-a-to-b)
              (should (= (length emrs-dirdiff-test--warnings) 1))
              (should (string-match-p "\\`Copy A → B failed on only-a.txt: .*; 1 of 2 done\\'"
                                      (cadr (car emrs-dirdiff-test--warnings))))
              (should (eq (nth 2 (car emrs-dirdiff-test--warnings)) :error)))
            (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
            ;; changed.txt was copied before the failure and rescanned.
            (should (equal (emrs-dirdiff-test--read (expand-file-name "changed.txt" b)) "a\nb\nc\n"))
            (should-not (gethash "changed.txt" emrs-dirdiff--items))
            ;; only-a.txt failed; it stays marked and different.
            (should-not (file-exists-p (expand-file-name "only-a.txt" b)))
            (should (equal (plist-get (gethash "only-a.txt" emrs-dirdiff--items) :status) "only-a"))
            (should (gethash "only-a.txt" emrs-dirdiff--marks))
            (should-not (gethash "changed.txt" emrs-dirdiff--marks)))
        (set-file-modes (concat a "/only-a.txt") #o644)))))

(ert-deftest emrs-dirdiff-test-rescan-queue ()
  "Rescans queue behind a running stream, covered paths merge, and run in turn."
  (emrs-dirdiff-test--with-fixture (_root _a b buffer)
    (with-current-buffer buffer
      (emrs-dirdiff-test--put b "deep/er/n.txt" "1\n")
      (let ((emrs-dirdiff--stream 'running))
        (emrs-dirdiff--rescan-paths '("deep/er" "only-a.txt"))
        (should (equal emrs-dirdiff--rescan-queue '("deep/er" "only-a.txt")))
        (emrs-dirdiff--rescan-paths '("deep" "deep/er/n.txt"))
        (should (equal emrs-dirdiff--rescan-queue '("only-a.txt" "deep"))))
      (emrs-dirdiff--drain-rescans)
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should-not emrs-dirdiff--rescan-queue)
      (should-not (gethash "deep/er/n.txt" emrs-dirdiff--items))
      (should (gethash "only-a.txt" emrs-dirdiff--items)))))

;;;; Actions act only on what the comparison showed (ADR 0002)

(defmacro emrs-dirdiff-test--with-trees (vars setup &rest body)
  "Bind VARS (ROOT A B BUFFER), build the trees with SETUP, compare, run BODY.
A and B exist (empty) when SETUP runs; the comparison has finished when
BODY runs; everything is cleaned up."
  (declare (indent 2))
  (pcase-let ((`(,root ,a ,b ,buffer) vars))
    `(let* ((,root (make-temp-file "emrs-dirdiff-tr" t))
            (,a (concat ,root "/a"))
            (,b (concat ,root "/b"))
            (,buffer nil))
       (ignore ,root ,a ,b)
       (unwind-protect
           (progn
             (make-directory ,a)
             (make-directory ,b)
             ,setup
             (setq ,buffer (emrs-dirdiff--open ,a ,b))
             (should (eq (emrs-dirdiff-test--wait-done ,buffer) 'done))
             ,@body)
         (when (buffer-live-p ,buffer) (kill-buffer ,buffer))
         (emrs-dirdiff-test--delete-tree ,root)))))

(defun emrs-dirdiff-test--delete-tree (dir)
  "Delete DIR, which a test made, also when parts of it are write-protected."
  (set-file-modes dir #o700)
  (dolist (file (directory-files dir t directory-files-no-dot-files-regexp))
    (when (eq (car (file-attributes file)) t)
      (emrs-dirdiff-test--delete-tree file)))
  (delete-directory dir t))

(defun emrs-dirdiff-test--names (dir)
  "The names in DIR other than . and .., sorted."
  (sort (directory-files dir nil directory-files-no-dot-files-regexp) #'string<))

(ert-deftest emrs-dirdiff-test-delete-names-identical ()
  "The question of `D' names identical entries; copying leaves them out."
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (dolist (name '("s1" "s2" "d/s3"))
          (dolist (dir (list a b)) (emrs-dirdiff-test--put dir name "same")))
        (emrs-dirdiff-test--put a "only" "x")
        (emrs-dirdiff-test--put a "mixed/new" "x")
        (dolist (dir (list a b)) (emrs-dirdiff-test--put dir "mixed/same" "same")))
    (with-current-buffer buffer
      (emrs-dirdiff-toggle-same)
      (should (emrs-dirdiff-test--wait
               (lambda () (eq (car (gethash "" emrs-dirdiff--same)) 'done))))
      (emrs-dirdiff--redraw)
      (dolist (path '("s1" "s2" "d" "only")) (puthash path t emrs-dirdiff--marks))
      (emrs-dirdiff-test--answering nil ?a
        (emrs-dirdiff-delete)
        (should (equal (car emrs-dirdiff-test--prompts)
                       "Delete 4 entries (4 in A), 3 identical, 1 directory with everything in it:\n  d (A; identical)\n  only (A)\n  s1 (A; identical)\n  s2 (A; identical)\nProceed? ")))
      ;; An entry deleted on both sides is one identical entry.
      (clrhash emrs-dirdiff--marks)
      (emrs-dirdiff-test--goto "s1")
      (emrs-dirdiff-test--answering t ?c
        (emrs-dirdiff-delete)
        (should (equal (car emrs-dirdiff-test--prompts)
                       "Delete 2 entries (1 in A, 1 in B), 1 identical:\n  s1 (A; identical)\n  s1 (B; identical)\nProceed? ")))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should-not (file-exists-p (concat a "/s1")))
      (should-not (file-exists-p (concat b "/s1")))
      ;; A directory with a difference in it is not identical.
      (should (equal (emrs-dirdiff-test--delete-row "mixed" ?a) "  mixed (A)"))
      ;; The rescan of s1 dropped the cached list of its directory.
      (should (emrs-dirdiff-test--wait
               (lambda () (eq (car (gethash "" emrs-dirdiff--same)) 'done))))
      (emrs-dirdiff--redraw)
      (emrs-dirdiff-test--goto "s2")
      (emrs-dirdiff-test--answering t nil
        (emrs-dirdiff-copy-a-to-b)
        (should (equal emrs-dirdiff-test--messages
                       '("Nothing to copy A → B: s2 (identical)")))))))

(ert-deftest emrs-dirdiff-test-question-names-what-the-filter-hides ()
  "The question counts the entries an action takes along unseen."
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (dolist (name '("dir/c.txt" "dir/c.dat"))
          (emrs-dirdiff-test--put a name "1")
          (emrs-dirdiff-test--put b name "22"))
        (dolist (name '("dir/sub/s.txt" "dir/sub/s.dat"))
          (dolist (dir (list a b)) (emrs-dirdiff-test--put dir name "same")))
        (emrs-dirdiff-test--put a "dir/a.dat" "x")
        (emrs-dirdiff-test--put b "dir/b.dat" "x")
        (emrs-dirdiff-test--put a "one/x" "x")
        (dolist (dir (list a b)) (make-directory (concat dir "/empty"))))
    (with-current-buffer buffer
      (cl-flet ((question (command path side)
                  (when path (emrs-dirdiff-test--goto path))
                  (emrs-dirdiff-test--answering nil side
                    (funcall command)
                    (car emrs-dirdiff-test--prompts))))
        ;; Nothing is said without a filter, or when it hides nothing.
        (should-not (string-search "filter" (question #'emrs-dirdiff-copy-a-to-b "dir" nil)))
        (should-not (string-search "filter" (question #'emrs-dirdiff-delete "dir" ?c)))
        (emrs-dirdiff-filter-name "dir")
        (should-not (string-search "filter" (question #'emrs-dirdiff-copy-a-to-b "dir" nil)))
        (should-not (string-search "filter" (question #'emrs-dirdiff-delete "dir" ?c)))
        (emrs-dirdiff-filter-name "txt")
        (should (equal (question #'emrs-dirdiff-copy-a-to-b "dir" nil)
                       "Copy 3 entries A → B, 2 hidden by the filter: 2 files overwritten:\n  dir/a.dat (new; hidden by the filter)\n  dir/c.dat (overwrite; hidden by the filter)\n  dir/c.txt (overwrite)\nProceed? "))
        ;; Only what is on the side: a.dat, c.dat and the identical s.dat.
        (should (equal (question #'emrs-dirdiff-delete "dir" ?a)
                       "Delete 1 entry (1 in A), 1 directory with everything in it, 3 hidden by the filter:\n  dir (A; 3 in it hidden by the filter)\nProceed? "))
        ;; Each entry once: b.dat too.
        (should (equal (question #'emrs-dirdiff-delete "dir" ?c)
                       "Delete 2 entries (1 in A, 1 in B), 2 directories with everything in it, 4 hidden by the filter:\n  dir (A; 3 in it hidden by the filter)\n  dir (B; 3 in it hidden by the filter)\nProceed? "))
        ;; Marks on hidden rows.
        (dolist (path '("one" "dir/c.txt")) (puthash path t emrs-dirdiff--marks))
        (should (equal (question #'emrs-dirdiff-delete nil ?a)
                       "Delete 2 entries (2 in A), 1 directory with everything in it, 1 hidden by the filter:\n  dir/c.txt (A)\n  one (A; hidden by the filter)\nProceed? "))
        (should (string-prefix-p "Copy 2 entries A → B, 1 hidden by the filter: 1 file overwritten:\n"
                                 (question #'emrs-dirdiff-copy-a-to-b nil nil)))
        ;; A directory without entries is hidden itself.
        (clrhash emrs-dirdiff--marks)
        (puthash "empty" t emrs-dirdiff--marks)
        (should (string-search "\n  empty (A; identical; hidden by the filter)\n"
                               (question #'emrs-dirdiff-delete nil ?a)))
        ;; The status filter hides identical entries, whatever `s' says.
        (clrhash emrs-dirdiff--marks)
        (emrs-dirdiff-filter-name "")
        (emrs-dirdiff-cycle-status-filter)
        (should (string-search "dir (B; 3 in it hidden by the filter)"
                               (question #'emrs-dirdiff-delete "dir" ?b)))))))

(ert-deftest emrs-dirdiff-test-tilde-names ()
  "Entries named ~ map inside the roots; copy and delete never reach $HOME."
  (let* ((home (make-temp-file "emrs-dirdiff-home" t))
         (process-environment (cons (concat "HOME=" home) process-environment))
         (abbreviated-home-dir nil))
    (unwind-protect
        (progn
          (emrs-dirdiff-test--put home "sentinel" "keep")
          ;; The fake home is the one `expand-file-name' would use.
          (should (equal (expand-file-name "~" "/tmp/") (directory-file-name home)))
          (emrs-dirdiff-test--with-trees (_root a b buffer)
              (progn
                (emrs-dirdiff-test--put a "~/x" "1\n")
                (emrs-dirdiff-test--put b "~/x" "2\n"))
            (with-current-buffer buffer
              (should (equal (emrs-dirdiff--file "~" 'a) (concat a "/~")))
              (should (equal (emrs-dirdiff--file "~/x" 'b) (concat b "/~/x")))
              (should (equal (plist-get (gethash "~/x" emrs-dirdiff--items) :status) "changed"))
              (emrs-dirdiff-test--goto "~")
              (emrs-dirdiff-test--answering t nil
                (emrs-dirdiff-copy-a-to-b)
                (should (equal emrs-dirdiff-test--prompts
                               '("Copy 1 entry A → B: 1 file overwritten:\n  ~/x (overwrite)\nProceed? "))))
              (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
              (should (equal (emrs-dirdiff-test--read (concat b "/~/x")) "1\n"))
              (should (equal (emrs-dirdiff-test--names home) '("sentinel")))
              ;; ~ is identical now; show it and delete it in B.
              (emrs-dirdiff-toggle-same)
              (emrs-dirdiff-test--goto "~")
              (emrs-dirdiff-test--answering t ?b
                (emrs-dirdiff-delete)
                (should (equal (car emrs-dirdiff-test--prompts)
                               "Delete 1 entry (1 in B), 1 identical, 1 directory with everything in it:\n  ~ (B; identical)\nProceed? ")))
              (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
              (should-not (file-exists-p (concat b "/~")))
              (should (file-exists-p (concat a "/~/x")))
              (should (equal (emrs-dirdiff-test--names home) '("sentinel")))
              (should (equal (emrs-dirdiff-test--read (concat home "/sentinel")) "keep")))))
      (delete-directory home t))))

(ert-deftest emrs-dirdiff-test-copy-replaces-symlink-in-target ()
  "A link in the target directory to a directory outside is replaced, not written through."
  (emrs-dirdiff-test--with-trees (root a b buffer)
      (progn
        (emrs-dirdiff-test--put a "sub/same" "s")
        (emrs-dirdiff-test--put b "sub/same" "s")
        (emrs-dirdiff-test--put a "sub/d/f" "from a")
        (emrs-dirdiff-test--put root "outside/keep" "keep")
        (make-symbolic-link (concat root "/outside") (concat b "/sub/d")))
    (with-current-buffer buffer
      (should (equal (plist-get (gethash "sub/d" emrs-dirdiff--items) :status) "kind"))
      (emrs-dirdiff-test--goto "sub")
      (emrs-dirdiff-test--answering t nil
        (emrs-dirdiff-copy-a-to-b)
        (should (equal emrs-dirdiff-test--prompts
                       '("Copy 1 entry A → B: 1 symbolic link replaced (deleted):\n  sub/d (replace)\nProceed? "))))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should (equal (emrs-dirdiff-test--names (concat root "/outside")) '("keep")))
      (should-not (file-symlink-p (concat b "/sub/d")))
      (should (equal (emrs-dirdiff-test--read (concat b "/sub/d/f")) "from a"))
      (should-not (gethash "sub/d" emrs-dirdiff--items)))))

(ert-deftest emrs-dirdiff-test-copy-refuses-linked-parent ()
  "A directory above the target replaced by a link after the comparison: skipped."
  (emrs-dirdiff-test--with-fixture (root a b buffer)
    ;; The same files, reached through a link: only the parent check stops it.
    (rename-file (concat b "/deep") (concat root "/outside"))
    (make-symbolic-link (concat root "/outside") (concat b "/deep"))
    (with-current-buffer buffer
      (emrs-dirdiff-test--goto "deep/er/n.txt")
      (emrs-dirdiff-test--answering t nil
        (emrs-dirdiff-copy-a-to-b)
        (should (member "Copy A → B: 0 of 1 done; skipped, deep/er/n.txt (changed since the comparison); press g to compare again"
                        emrs-dirdiff-test--messages)))
      (should-not emrs-dirdiff--rescan-queue)
      (should (equal (emrs-dirdiff-test--read (concat root "/outside/er/n.txt")) "2\n"))
      (should (equal (emrs-dirdiff-test--read (concat a "/deep/er/n.txt")) "1\n")))))

(ert-deftest emrs-dirdiff-test-copy-directory-copies-listed-differences ()
  "Copying a directory present on both sides copies the listed differences
entry by entry; ignored files and entries only in the target stay; a
nested kind difference is replaced."
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (dolist (dir (list a b))
          (emrs-dirdiff-test--put dir ".ignore" "*.log\n"))
        (emrs-dirdiff-test--put a "top/a.log" "from a")
        (emrs-dirdiff-test--put b "top/a.log" "from b")
        (emrs-dirdiff-test--put a "top/deep/x" "1\n")
        (emrs-dirdiff-test--put b "top/deep/x" "22\n")
        (emrs-dirdiff-test--put b "top/only-b" "b")
        (emrs-dirdiff-test--put a "top/k" "file")
        (emrs-dirdiff-test--put b "top/k/inner" "dir")
        (emrs-dirdiff-test--put a "top/new/n" "n"))
    (with-current-buffer buffer
      (emrs-dirdiff-test--goto "top")
      (emrs-dirdiff-test--answering t nil
        (emrs-dirdiff-copy-a-to-b)
        (should (equal emrs-dirdiff-test--prompts
                       '("Copy 3 entries A → B: 1 file overwritten, 1 directory replaced (deleted, with 1 file not in the comparison):\n  top/deep/x (overwrite)\n  top/k (replace; 1 file in it not in the comparison)\n  top/new (new)\nProceed? ")))
        (should (member "Copy A → B: 3 of 3 done" emrs-dirdiff-test--messages)))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should (equal (emrs-dirdiff-test--read (concat b "/top/a.log")) "from b"))
      (should (equal (emrs-dirdiff-test--read (concat b "/top/only-b")) "b"))
      (should (equal (emrs-dirdiff-test--read (concat b "/top/deep/x")) "1\n"))
      (should (equal (emrs-dirdiff-test--read (concat b "/top/k")) "file"))
      (should (equal (emrs-dirdiff-test--read (concat b "/top/new/n")) "n"))
      (should (equal (hash-table-keys emrs-dirdiff--items) '("top/only-b"))))))

(ert-deftest emrs-dirdiff-test-actions-skip-entries-changed-on-disk ()
  "An entry that changed on disk after the comparison is skipped and reported."
  (emrs-dirdiff-test--with-fixture (_root a b buffer)
    ;; only-a.txt became a directory; changed.txt in A has another size;
    ;; n.txt in B has another time.
    (delete-file (concat a "/only-a.txt"))
    (emrs-dirdiff-test--put a "only-a.txt/inside" "new")
    (emrs-dirdiff-test--put a "changed.txt" "longer contents\n")
    (set-file-times (concat b "/deep/er/n.txt") 1600000000)
    (with-current-buffer buffer
      (puthash "only-a.txt" t emrs-dirdiff--marks)
      (emrs-dirdiff-test--answering t nil
        (emrs-dirdiff-delete)
        (should (member "Delete: 0 of 1 done; skipped, only-a.txt (changed since the comparison); press g to compare again"
                        emrs-dirdiff-test--messages)))
      (should (file-exists-p (concat a "/only-a.txt/inside")))
      (should (gethash "only-a.txt" emrs-dirdiff--marks))
      (clrhash emrs-dirdiff--marks)
      (puthash "changed.txt" t emrs-dirdiff--marks)
      (puthash "deep/er/n.txt" t emrs-dirdiff--marks)
      (emrs-dirdiff-test--answering t nil
        (emrs-dirdiff-copy-a-to-b)
        (should (member "Copy A → B: 0 of 2 done; skipped, changed.txt (changed since the comparison), deep/er/n.txt (changed since the comparison); press g to compare again"
                        emrs-dirdiff-test--messages)))
      (should (equal (emrs-dirdiff-test--read (concat b "/changed.txt")) "a\nB\nc\nd\n"))
      (should (equal (emrs-dirdiff-test--read (concat b "/deep/er/n.txt")) "2\n"))
      (should (= (hash-table-count emrs-dirdiff--marks) 2)))))

(ert-deftest emrs-dirdiff-test-actions-refuse-unknown-and-comparing ()
  "Marks the model does not know and entries still compared are left out."
  (emrs-dirdiff-test--with-fixture (_root _a b buffer)
    (with-current-buffer buffer
      (puthash "no/such" t emrs-dirdiff--marks)
      (puthash "changed.txt" t emrs-dirdiff--marks)
      (emrs-dirdiff-test--answering t nil
        (emrs-dirdiff-copy-a-to-b)
        (should (equal emrs-dirdiff-test--prompts
                       '("Copy 1 entry A → B: 1 file overwritten:\n  changed.txt (overwrite)\nLeft out: no/such (not in the comparison)\nProceed? "))))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (clrhash emrs-dirdiff--marks)
      ;; A directory whose `done' item has not arrived is still compared.
      (let ((emrs-dirdiff--state 'running))
        (remhash "deep" emrs-dirdiff--done)
        (puthash "deep" t emrs-dirdiff--marks)
        (should (eq (emrs-dirdiff--status "deep") 'changed))
        (remhash "deep/er/n.txt" emrs-dirdiff--items)
        (emrs-dirdiff--count '(:path "deep/er/n.txt" :status "changed") -1)
        (should (eq (emrs-dirdiff--status "deep") 'comparing))
        (emrs-dirdiff-test--answering t ?a
          (emrs-dirdiff-copy-a-to-b)
          (emrs-dirdiff-delete)
          (should-not emrs-dirdiff-test--prompts)
          (should (member "Nothing to copy A → B: deep (still being compared)"
                          emrs-dirdiff-test--messages))
          (should (member "Nothing to delete: deep (still being compared)"
                          emrs-dirdiff-test--messages))))
      (should (file-exists-p (concat b "/deep/er/n.txt"))))))

(ert-deftest emrs-dirdiff-test-mark-kept-unless-all-done ()
  "Deleting on both sides: a failure on B keeps the mark although A was done."
  (skip-unless (not (zerop (user-uid))))
  (emrs-dirdiff-test--with-fixture (_root a b buffer)
    (with-current-buffer buffer
      (puthash "changed.txt" t emrs-dirdiff--marks)
      (unwind-protect
          (progn
            (set-file-modes b #o555)
            (emrs-dirdiff-test--answering t ?c
              (emrs-dirdiff-delete)
              (should (string-match-p "\\`Delete failed on changed.txt: .*; 1 of 2 done\\'"
                                      (cadr (car emrs-dirdiff-test--warnings))))))
        (set-file-modes b #o755))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should-not (file-exists-p (concat a "/changed.txt")))
      (should (file-exists-p (concat b "/changed.txt")))
      (should (gethash "changed.txt" emrs-dirdiff--marks))
      (should (equal (plist-get (gethash "changed.txt" emrs-dirdiff--items) :status) "only-b")))))

(ert-deftest emrs-dirdiff-test-quit-during-action ()
  "C-g during an action reports what was done and still compares again."
  (emrs-dirdiff-test--with-fixture (_root _a b buffer)
    (with-current-buffer buffer
      (puthash "changed.txt" t emrs-dirdiff--marks)
      (puthash "deep/er/n.txt" t emrs-dirdiff--marks)
      (let ((copy (symbol-function 'copy-file))
            (calls 0)
            (quitted nil))
        (emrs-dirdiff-test--answering t nil
          (cl-letf (((symbol-function 'copy-file)
                     (lambda (&rest args)
                       (if (= (cl-incf calls) 2)
                           (signal 'quit nil)
                         (apply copy args)))))
            (condition-case nil
                (emrs-dirdiff-copy-a-to-b)
              (quit (setq quitted t))))
          (should quitted)
          (should (member "Copy A → B interrupted: 1 of 2 done" emrs-dirdiff-test--messages))))
      (should (or emrs-dirdiff--stream emrs-dirdiff--rescan-queue))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should (equal (emrs-dirdiff-test--read (concat b "/changed.txt")) "a\nb\nc\n"))
      (should-not (gethash "changed.txt" emrs-dirdiff--items))
      (should (gethash "deep/er/n.txt" emrs-dirdiff--items))
      (should-not (gethash "changed.txt" emrs-dirdiff--marks))
      (should (gethash "deep/er/n.txt" emrs-dirdiff--marks)))))

(ert-deftest emrs-dirdiff-test-partly-readable-directory ()
  "A directory read in part shows ! and its message, expands, and its
differences are copied; one whose listing failed as a whole does not expand."
  (with-temp-buffer
    (emrs-dirdiff-mode)
    (setq emrs-dirdiff--a "/nonexistent/emrs-dirdiff/a/"
          emrs-dirdiff--b "/nonexistent/emrs-dirdiff/b/"
          emrs-dirdiff--state 'done)
    (dolist (item '((:path "sub" :kind "dir" :status "error"
                     :a (:size 0 :mtime 1.0) :b (:size 0 :mtime 1.0)
                     :message "some entries could not be read: Permission denied")
                    (:path "sub/x.txt" :kind "file" :status "changed"
                     :a (:size 1 :mtime 1.0) :b (:size 2 :mtime 1.0))
                    (:path "bad" :kind "dir" :status "error" :message "Permission denied")
                    (:path "sub" :kind "dir" :status "done" :same 0)
                    (:path "" :kind "dir" :status "done" :same 0)))
      (emrs-dirdiff--model-add item))
    (emrs-dirdiff--redraw)
    (should (emrs-dirdiff--expandable-p "sub"))
    (should-not (emrs-dirdiff--expandable-p "bad"))
    (should (equal (emrs-dirdiff-test--body (current-buffer))
                   '("!    bad/                   Permission denied"
                     "!  ▾ sub/                   some entries could not be read: Permission denied"
                     "M      x.txt                1 → 2")))
    ;; Folding and navigation treat it as a directory with differences.
    (emrs-dirdiff-test--goto "sub")
    (should (emrs-dirdiff--directory-difference-p))
    (emrs-dirdiff-toggle-fold)
    (should (equal (cadr (emrs-dirdiff-test--body (current-buffer)))
                   "!  ▸ sub/                   some entries could not be read: Permission denied"))
    (emrs-dirdiff-toggle-fold)
    ;; Copying it plans its listed differences; the error is mentioned.
    (emrs-dirdiff-test--goto "sub")
    (emrs-dirdiff-test--answering nil nil
      (emrs-dirdiff-copy-a-to-b)
      (should (equal emrs-dirdiff-test--prompts
                     '("Copy 1 entry A → B: 1 file overwritten:\n  sub/x.txt (overwrite)\nLeft out: sub (some entries could not be read: Permission denied)\nProceed? "))))
    ;; A directory whose listing failed as a whole is left out.
    (emrs-dirdiff-test--goto "bad")
    (emrs-dirdiff-test--answering nil nil
      (emrs-dirdiff-copy-a-to-b)
      (should-not emrs-dirdiff-test--prompts)
      (should (member "Nothing to copy A → B: bad (could not be compared)"
                      emrs-dirdiff-test--messages)))))

;;;; Point after an action

(ert-deftest emrs-dirdiff-test-point-after-action ()
  "When the entry at point is gone after an action, point goes to the next
one beside it, else to the previous one, and to the directory only when
nothing is left in it."
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (dolist (name '("d/one" "d/three" "d/two" "e/x" "z"))
          (emrs-dirdiff-test--put a name "a"))
        (dolist (name '("d/same" "e/same"))
          (emrs-dirdiff-test--put a name "s")
          (emrs-dirdiff-test--put b name "s")))
    (with-current-buffer buffer
      (emrs-dirdiff-test--goto "d/three")
      (dolist (next '("d/two" "d/one" "e"))
        (emrs-dirdiff-test--answering t nil
          (emrs-dirdiff-delete))
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
        (should (equal (emrs-dirdiff--path-at-point) next)))
      (should (equal (emrs-dirdiff-test--names (concat a "/d")) '("same")))
      ;; A folded directory hides its entries: point goes to it.
      (emrs-dirdiff-test--goto "e/x")
      (emrs-dirdiff-toggle-fold-all)
      (should (equal (emrs-dirdiff--path-at-point) "e")))))

;;;; What an action deletes without having shown it

(ert-deftest emrs-dirdiff-test-delete-names-unshown-files ()
  "The question counts the files in a directory the comparison did not show."
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (emrs-dirdiff-test--put a ".ignore" "*.log\n")
        (emrs-dirdiff-test--put b ".ignore" "*.log\n")
        (emrs-dirdiff-test--put a "one/x.log" "ignored")
        (emrs-dirdiff-test--put a "one/.git/config" "skipped")
        (emrs-dirdiff-test--put a "both/same" "s")
        (emrs-dirdiff-test--put b "both/same" "s")
        (emrs-dirdiff-test--put a "both/changed" "1")
        (emrs-dirdiff-test--put b "both/changed" "22")
        (emrs-dirdiff-test--put a "both/sub/only" "o")
        (emrs-dirdiff-test--put a "both/k/x" "dir")
        (emrs-dirdiff-test--put b "both/k" "file")
        (emrs-dirdiff-test--put b "both/only-b" "b")
        (emrs-dirdiff-test--put b "both/y.log" "ignored"))
    (with-current-buffer buffer
      (cl-flet ((question (path side)
                  (emrs-dirdiff-test--goto path)
                  (emrs-dirdiff-test--answering nil side
                    (emrs-dirdiff-delete)
                    (car emrs-dirdiff-test--prompts))))
        ;; The row counts them but does not say that they are ignored.
        (should (string-match-p "^A    one/ +2 files$"
                                (string-join (emrs-dirdiff-test--body buffer) "\n")))
        (should (equal (question "one" nil)
                       "Delete 1 entry (1 in A), 1 directory with everything in it, 2 ignored or hidden files:\n  one (A; 2 ignored or hidden files in it)\nProceed? "))
        ;; Added since the comparison.
        (emrs-dirdiff-test--put a "one/new" "n")
        (should (equal (question "one" nil)
                       "Delete 1 entry (1 in A), 1 directory with everything in it, 1 file not in the comparison, 2 ignored or hidden files, 1 changed since the comparison:\n  one (A; 1 file in it not in the comparison; 2 ignored or hidden files in it; changed since the comparison)\nProceed? "))
        ;; A directory on one side in one on both sides.
        (emrs-dirdiff-test--put a "both/sub/z.log" "ignored")
        (emrs-dirdiff--rescan-paths '("both/sub"))
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
        (should (string-search
                 "both (A; 1 file in it not in the comparison; 1 ignored or hidden file in it)"
                 (question "both" ?a)))
        ;; The contents of the directory of a kind difference were not listed.
        (should (string-match-p "both (A; 1 file in it" (question "both" ?a)))
        (should (string-match-p "both (B; 1 file in it" (question "both" ?b)))
        (delete-file (concat b "/both/y.log"))
        (should (equal (question "both" ?b)
                       "Delete 1 entry (1 in B), 1 directory with everything in it:\n  both (B)\nProceed? "))))))

(ert-deftest emrs-dirdiff-test-question-names-replaced-files ()
  "New files are named although as many others are gone since the comparison."
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (dolist (name '("d/1" "d/2" "d/sub/3" "e/1"))
          (emrs-dirdiff-test--put a name "old"))
        (dolist (name '("both/s1" "both/sub/s2" "both/sub/s3" "both/s4"))
          (dolist (dir (list a b)) (emrs-dirdiff-test--put dir name "same")))
        (emrs-dirdiff-test--put b "both/one/x" "x")
        (emrs-dirdiff-test--put b "both/c" "c"))
    (with-current-buffer buffer
      (emrs-dirdiff-toggle-same)
      (emrs-dirdiff--redraw)
      (cl-flet ((row (path side)
                  (emrs-dirdiff-test--goto path)
                  (emrs-dirdiff-test--answering nil side
                    (emrs-dirdiff-delete)
                    (nth 1 (split-string (car emrs-dirdiff-test--prompts) "\n")))))
        (should (equal (row "d" nil) "  d (A)"))
        (should (equal (row "both" ?b) "  both (B)"))
        ;; The same number of files, but others.
        (dolist (name '("1" "2" "sub/3"))
          (delete-file (concat a "/d/" name))
          (emrs-dirdiff-test--put a (concat "d/" name "-new") "precious"))
        (should (equal (row "d" nil) "  d (A; changed since the comparison)"))
        (emrs-dirdiff-test--answering nil nil
          (emrs-dirdiff-delete)
          (should (string-prefix-p
                   "Delete 1 entry (1 in A), 1 directory with everything in it, 1 changed since the comparison:\n"
                   (car emrs-dirdiff-test--prompts))))
        ;; An edit that keeps the size.
        (emrs-dirdiff-test--put a "e/1" "new")
        (set-file-times (concat a "/e/1") 1000)
        (should (equal (row "e" nil) "  e (A; changed since the comparison)"))
        ;; On both sides: a rename, a one-sided directory in it, an edit.
        (rename-file (concat b "/both/sub/s2") (concat b "/both/sub/s2-new"))
        (should (equal (row "both" ?b) "  both (B; 1 file in it not in the comparison)"))
        (should (equal (row "both" ?a) "  both (A)"))
        (rename-file (concat b "/both/sub/s2-new") (concat b "/both/sub/s2"))
        (rename-file (concat b "/both/one/x") (concat b "/both/one/y"))
        (should (equal (row "both" ?b) "  both (B; changed since the comparison)"))
        (rename-file (concat a "/both/s1") (concat a "/both/s1-new"))
        (emrs-dirdiff-test--put a "both/s4" "longer than it was")
        (should (equal (row "both" ?a)
                       "  both (A; 1 file in it not in the comparison; changed since the comparison)"))
        ;; An item without a digest, as older modules send.
        (let ((item (gethash "d" emrs-dirdiff--items)))
          (puthash "d" (list :path "d" :kind "dir" :status "only-a" :a (plist-get item :a) :files 3)
                   emrs-dirdiff--items)
          (should (equal (row "d" nil) "  d (A)"))
          (delete-file (concat a "/d/1-new"))
          (should (equal (row "d" nil) "  d (A; changed since the comparison)")))))))

(ert-deftest emrs-dirdiff-test-one-sided-count-is-a-lower-bound ()
  "The row of a one-sided directory says when it could not all be counted."
  (skip-unless (not (zerop (user-uid))))
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (dolist (name '("d/x" "d/y" "d/p/z" "d/q/z"))
          (emrs-dirdiff-test--put a name "x"))
        (emrs-dirdiff-test--put b "e/p/z" "x")
        (dolist (dir (list (concat a "/d/p") (concat a "/d/q") (concat b "/e/p")))
          (set-file-modes dir 0)))
    (let ((body (emrs-dirdiff-test--body buffer)))
      (should (member "A    d/                     at least 2 files (2 directories unreadable)" body))
      (should (member "B    e/                     at least 0 files (1 directory unreadable)" body)))
    (with-current-buffer buffer
      (should (equal (emrs-dirdiff-test--delete-row "d" nil)
                     "  d (A; part of it cannot be read)")))))

(defun emrs-dirdiff-test--delete-row (path side)
  "What the question of `D' says about PATH on SIDE; nothing is deleted."
  (emrs-dirdiff-test--goto path)
  (emrs-dirdiff-test--answering nil side
    (emrs-dirdiff-delete)
    (nth 1 (split-string (car emrs-dirdiff-test--prompts) "\n"))))

(ert-deftest emrs-dirdiff-test-question-ignores-what-is-no-change ()
  "Changes of permissions, links and times of directories are not named."
  (emrs-dirdiff-test--with-trees (root a _b buffer)
      (progn
        (dolist (name '("mode" "link" "lock"))
          (emrs-dirdiff-test--put a (concat name "/sub/f") "x"))
        (add-name-to-file (concat a "/link/sub/f") (concat root "/other")))
    ;; The times of these changes differ from those of the comparison.
    (sleep-for 0.02)
    (set-file-modes (concat a "/mode/sub/f") #o600)
    (delete-file (concat root "/other"))
    (make-symbolic-link "me@host.1:2" (concat a "/lock/sub/.#f"))
    (delete-file (concat a "/lock/sub/.#f"))
    (with-current-buffer buffer
      (dolist (name '("mode" "link" "lock"))
        (should (equal (emrs-dirdiff-test--delete-row name nil) (format "  %s (A)" name)))))))

(ert-deftest emrs-dirdiff-test-question-about-unsearchable-directory ()
  "A directory of mode r-- is not said to have changed when it has not."
  (skip-unless (not (zerop (user-uid))))
  (emrs-dirdiff-test--with-trees (_root a _b buffer)
      (progn
        (emrs-dirdiff-test--put a "d/sub/f" "x")
        (set-file-modes (concat a "/d/sub") #o444))
    (with-current-buffer buffer
      (should-not (string-search "changed" (emrs-dirdiff-test--delete-row "d" nil))))))

(ert-deftest emrs-dirdiff-test-question-about-names-not-utf-8 ()
  "Files whose names are not UTF-8 are known; a new one is still named."
  (skip-unless (memq system-type '(gnu/linux berkeley-unix)))
  (let ((bad (string-to-multibyte "\xe4\xf6")))
    (emrs-dirdiff-test--with-trees (_root a b buffer)
        (progn
          (dolist (dir (list a b))
            (emrs-dirdiff-test--put dir (concat "d/same" bad) "x")
            (emrs-dirdiff-test--put dir (concat "d/" bad "/same") "x"))
          (emrs-dirdiff-test--put b (concat "d/changed" bad) "x")
          (emrs-dirdiff-test--put a (concat "d/changed" bad) "other")
          (emrs-dirdiff-test--put a (concat "d/one" bad "/f") "x")
          (emrs-dirdiff-test--put a "d/plain" "x"))
      (with-current-buffer buffer
        (emrs-dirdiff-toggle-same)
        (emrs-dirdiff--redraw)
        (should (equal (emrs-dirdiff-test--delete-row "d" ?a) "  d (A)"))
        (should (equal (emrs-dirdiff-test--delete-row "d" ?b) "  d (B)"))
        ;; The module gives these two one name, so one is not known.
        (emrs-dirdiff-test--put a (concat "d/same" (string-to-multibyte "\xf6\xe4")) "x")
        (should (equal (emrs-dirdiff-test--delete-row "d" ?a)
                       "  d (A; 1 file in it not in the comparison)"))
        (emrs-dirdiff-test--put a (concat "d/one" bad "/new") "x")
        (should (string-suffix-p "changed since the comparison)"
                                 (emrs-dirdiff-test--delete-row "d" ?a)))))))

(ert-deftest emrs-dirdiff-test-question-identical-only-when-compared ()
  "A directory that was not compared to the end is not called identical."
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (dolist (name '("d/x" "d/sub/y"))
        (dolist (dir (list a b)) (emrs-dirdiff-test--put dir name "same")))
    (with-current-buffer buffer
      (emrs-dirdiff-toggle-same)
      (should (equal (emrs-dirdiff-test--delete-row "d" ?a) "  d (A; identical)"))
      ;; A rescan of it, of something in it or above it did not finish.
      (dolist (path '("d" "d/sub" ""))
        (setq emrs-dirdiff--incomplete (list path))
        (should (equal (emrs-dirdiff-test--delete-row "d" ?a) "  d (A)")))
      (setq emrs-dirdiff--incomplete (list "dx" "other"))
      (should (equal (emrs-dirdiff-test--delete-row "d" ?a) "  d (A; identical)"))
      ;; Stopped before `d' was finished, but after `d/sub'.
      (setq emrs-dirdiff--incomplete nil)
      (remhash "d" emrs-dirdiff--done)
      (should (equal (emrs-dirdiff-test--delete-row "d" ?a)
                     "  d (A; not fully compared)"))
      (puthash "d" 'open emrs-dirdiff--folds)
      (emrs-dirdiff--redraw)
      (should (equal (emrs-dirdiff-test--delete-row "d/sub" ?a) "  d/sub (A; identical)"))
      (should-not (string-search "identical"
                                 (progn (emrs-dirdiff-test--goto "d")
                                        (emrs-dirdiff-test--answering nil ?a
                                          (emrs-dirdiff-delete)
                                          (car emrs-dirdiff-test--prompts))))))))

(ert-deftest emrs-dirdiff-test-question-totals-unreadable-directories ()
  "The first line counts unreadable directories, whichever lines are shown."
  (skip-unless (not (zerop (user-uid))))
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (dotimes (i 11)
          (emrs-dirdiff-test--put a (format "d%02d/x" i) "x"))
        (emrs-dirdiff-test--put a "k" "file")
        (emrs-dirdiff-test--put b "k/p/x" "x")
        (emrs-dirdiff-test--put b "k/q/x" "x")
        (dolist (dir (list (concat a "/d10") (concat b "/k/p") (concat b "/k/q")))
          (set-file-modes dir 0)))
    (with-current-buffer buffer
      (dotimes (i 11) (puthash (format "d%02d" i) t emrs-dirdiff--marks))
      (emrs-dirdiff-test--answering nil nil
        (emrs-dirdiff-delete)
        (should (string-prefix-p
                 "Delete 11 entries (11 in A), 11 directories with everything in it, 1 unreadable directory:\n"
                 (car emrs-dirdiff-test--prompts)))
        (should (string-search "\n  and 1 more\n" (car emrs-dirdiff-test--prompts))))
      (clrhash emrs-dirdiff--marks)
      (emrs-dirdiff-test--goto "k")
      (emrs-dirdiff-test--answering nil nil
        (emrs-dirdiff-copy-a-to-b)
        (should (equal (car emrs-dirdiff-test--prompts)
                       "Copy 1 entry A → B: 1 directory replaced (deleted, with 2 unreadable directories):\n  k (replace; part of it cannot be read)\nProceed? "))))))

(ert-deftest emrs-dirdiff-test-question-shown-directory-is-not-hidden ()
  "A directory that the filter shows for an entry on the other side only."
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (make-directory (concat a "/d"))
        (emrs-dirdiff-test--put b "d/x" "x"))
    (with-current-buffer buffer
      (emrs-dirdiff-filter-name "x")
      (should (equal (emrs-dirdiff-test--delete-row "d" ?a) "  d (A)"))
      ;; Marked, then hidden with everything in it.
      (puthash "d" t emrs-dirdiff--marks)
      (emrs-dirdiff-filter-name "other")
      (emrs-dirdiff-test--answering nil ?a
        (emrs-dirdiff-delete)
        (should (string-search "\n  d (A; hidden by the filter)\n"
                               (car emrs-dirdiff-test--prompts)))))))

(ert-deftest emrs-dirdiff-test-unshown-files-after-single-rescans ()
  "Rescans of single entries keep the counts right that the question uses."
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (dolist (name '("d/one" "d/two" "d/three"))
        (emrs-dirdiff-test--put a name "same")
        (emrs-dirdiff-test--put b name (if (equal name "d/one") "different" "same")))
    (with-current-buffer buffer
      (emrs-dirdiff-toggle-same)
      (should (emrs-dirdiff-test--wait
               (lambda () (eq (car (gethash "d" emrs-dirdiff--same)) 'done))))
      (cl-flet ((question ()
                  (emrs-dirdiff-test--goto "d")
                  (emrs-dirdiff-test--answering nil ?b
                    (emrs-dirdiff-delete)
                    (car emrs-dirdiff-test--prompts))))
        ;; d/one becomes identical.
        (emrs-dirdiff-test--goto "d/one")
        (emrs-dirdiff-test--answering t nil (emrs-dirdiff-copy-a-to-b))
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
        (should (eql (gethash "d" emrs-dirdiff--done) 3))
        (should (string-search "\n  d (B; identical)\n" (question)))
        ;; d/two exists only in B now; an ignored file is not hidden by that.
        (delete-file (concat a "/d/two"))
        (emrs-dirdiff--rescan-paths '("d/two"))
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
        (should (eql (gethash "d" emrs-dirdiff--done) 2))
        (should (eql (gethash "" emrs-dirdiff--done) 2))
        (emrs-dirdiff-test--put b "d/.git/x" "skipped")
        (should (string-search "\n  d (B; 1 file in it not in the comparison)\n" (question)))))))

(ert-deftest emrs-dirdiff-test-target-changed-during-question ()
  "What was added or changed while the question was open is not deleted."
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (emrs-dirdiff-test--put a "one/sub/x" "x")
        (emrs-dirdiff-test--put a "k" "file")
        (emrs-dirdiff-test--put b "k/sub/x" "x"))
    (with-current-buffer buffer
      (dolist (case (list (list "one" #'emrs-dirdiff-delete
                                (concat a "/one/sub") "Delete: 0 of 1 done")
                          (list "k" #'emrs-dirdiff-copy-a-to-b
                                (concat b "/k/sub") "Copy A → B: 0 of 1 done")))
        (pcase-let ((`(,path ,command ,dir ,done) case))
          (emrs-dirdiff-test--goto path)
          (emrs-dirdiff-test--answering
              (progn (emrs-dirdiff-test--put dir "new" "precious") t) nil
            (funcall command)
            (should (equal (car emrs-dirdiff-test--messages)
                           (format "%s; skipped, %s (changed since the question); press g to compare again"
                                   done path))))
          (should (equal (emrs-dirdiff-test--names dir) '("new" "x"))))))))

(ert-deftest emrs-dirdiff-test-kind-difference-changed-since ()
  "A side of a kind difference that has become another kind is not deleted."
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (emrs-dirdiff-test--put a "k/x" "dir")
        (emrs-dirdiff-test--put b "k" "file")
        (set-file-times (concat b "/k") 1600000000))
    (with-current-buffer buffer
      (delete-file (concat b "/k"))
      (make-symbolic-link "elsewhere" (concat b "/k"))
      (emrs-dirdiff-test--goto "k")
      (emrs-dirdiff-test--answering t ?b
        (emrs-dirdiff-delete)
        (should (string-match-p "0 of 1 done; skipped, k (changed since the comparison)"
                                (car emrs-dirdiff-test--messages))))
      (should (file-symlink-p (concat b "/k"))))))

(ert-deftest emrs-dirdiff-test-link-retargeted-since ()
  "A link that points elsewhere since the comparison is not replaced or deleted."
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (make-symbolic-link "one" (concat a "/l"))
        (make-symbolic-link "two" (concat b "/l"))
        (dolist (file (list (concat a "/l") (concat b "/l")))
          (set-file-times file 1600000000 'nofollow)))
    (with-current-buffer buffer
      (make-symbolic-link "precious" (concat b "/l") t)
      (emrs-dirdiff-test--goto "l")
      (dolist (command (list #'emrs-dirdiff-copy-a-to-b #'emrs-dirdiff-delete))
        (emrs-dirdiff-test--answering t ?b
          (funcall command)
          (should (string-search "skipped, l (changed since the comparison)"
                                 (car emrs-dirdiff-test--messages)))))
      (should (equal (file-symlink-p (concat b "/l")) "precious")))))

;; Retargeted within the same second to a target of equal length: size and
;; time to the second are what they were, only the target tells.

(defun emrs-dirdiff-test--link (target dir rel)
  "Make REL in DIR a link to TARGET with a fixed time."
  (let ((file (concat dir "/" rel)))
    (make-directory (file-name-directory file) t)
    (make-symbolic-link target file t)
    (set-file-times file 1600000000 'nofollow)
    (should (= (floor (float-time (file-attribute-modification-time
                                   (file-attributes file))))
               1600000000))))

(defun emrs-dirdiff-test--refused-p (command path)
  "Run COMMAND on PATH; non-nil when it was skipped as changed."
  (emrs-dirdiff-test--goto path)
  (emrs-dirdiff-test--answering t ?b
    (funcall command)
    (and (string-search (format "skipped, %s (changed since the comparison)" path)
                        (car emrs-dirdiff-test--messages))
         t)))

(ert-deftest emrs-dirdiff-test-link-retargeted-same-second ()
  "A link with another target of the same length and time is not acted on."
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (emrs-dirdiff-test--link "one" a "differs")
        (emrs-dirdiff-test--link "three" b "differs")
        (emrs-dirdiff-test--link "one" b "only")
        (emrs-dirdiff-test--link "one" b "kind")
        (emrs-dirdiff-test--put a "kind" "file")
        (emrs-dirdiff-test--link "one" a "same")
        (emrs-dirdiff-test--link "one" b "same"))
    (with-current-buffer buffer
      (emrs-dirdiff-toggle-same)
      (should (emrs-dirdiff-test--wait
               (lambda () (eq (car (gethash "" emrs-dirdiff--same)) 'done))))
      (emrs-dirdiff--redraw)
      (dolist (path '("differs" "only" "kind" "same"))
        (emrs-dirdiff-test--link (if (equal path "differs") "eerht" "two") b path))
      (dolist (path '("differs" "kind"))
        (should (emrs-dirdiff-test--refused-p #'emrs-dirdiff-copy-a-to-b path))
        (should (emrs-dirdiff-test--refused-p #'emrs-dirdiff-delete path)))
      (dolist (path '("only" "same"))
        (should (emrs-dirdiff-test--refused-p #'emrs-dirdiff-delete path)))
      (should (equal (file-symlink-p (concat b "/differs")) "eerht"))
      (dolist (path '("only" "kind" "same"))
        (should (equal (file-symlink-p (concat b "/" path)) "two"))))))

(ert-deftest emrs-dirdiff-test-link-retargeted-in-directory ()
  "The question about a directory says that a link in it was retargeted."
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (emrs-dirdiff-test--link "one" a "d/differs")
        (emrs-dirdiff-test--link "three" b "d/differs")
        (emrs-dirdiff-test--link "one" a "e/same")
        (emrs-dirdiff-test--link "one" b "e/same"))
    (with-current-buffer buffer
      (emrs-dirdiff-toggle-same)
      (emrs-dirdiff--redraw)
      (should (equal (emrs-dirdiff-test--delete-row "d" ?b) "  d (B)"))
      (emrs-dirdiff-test--link "eerht" b "d/differs")
      (emrs-dirdiff-test--link "two" b "e/same")
      (should (equal (emrs-dirdiff-test--delete-row "d" ?b)
                     "  d (B; changed since the comparison)"))
      (should (equal (emrs-dirdiff-test--delete-row "e" ?b)
                     "  e (B; identical; changed since the comparison)")))))

(ert-deftest emrs-dirdiff-test-link-target-not-utf-8 ()
  "A link with a target that is not UTF-8 has not changed by that."
  (skip-unless (memq system-type '(gnu/linux berkeley-unix)))
  ;; The last one is beyond Unicode, which Emacs reads as one character.
  (dolist (bytes '("x\377y" "x\355\240\200y" "x\364\220\200\200y" "x\342\202"))
    (let ((target (decode-coding-string bytes 'utf-8-unix)))
      (emrs-dirdiff-test--with-trees (_root a b buffer)
          (progn
            (emrs-dirdiff-test--link target b "only")
            (emrs-dirdiff-test--link target a "d/same")
            (emrs-dirdiff-test--link target b "d/same"))
        (with-current-buffer buffer
          (emrs-dirdiff-toggle-same)
          (emrs-dirdiff--redraw)
          (should (equal (emrs-dirdiff-test--delete-row "d" ?b) "  d (B; identical)"))
          (should-not (emrs-dirdiff-test--refused-p #'emrs-dirdiff-delete "only"))
          (should-not (file-attributes (concat b "/only"))))))))

(ert-deftest emrs-dirdiff-test-link-target-sent ()
  "Items carry the target of a link; an item without one is taken as before."
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (emrs-dirdiff-test--link "one" b "l")
        (emrs-dirdiff-test--put a "f" "x"))
    (with-current-buffer buffer
      (should (equal (plist-get (plist-get (gethash "l" emrs-dirdiff--items) :b) :target)
                     "one"))
      (should-not (plist-member (plist-get (gethash "f" emrs-dirdiff--items) :a) :target))
      ;; As a module built before targets were sent has it.
      (let ((item (gethash "l" emrs-dirdiff--items)))
        (puthash "l" (plist-put (copy-sequence item) :b
                                (list :size (plist-get (plist-get item :b) :size)
                                      :mtime (plist-get (plist-get item :b) :mtime)))
                 emrs-dirdiff--items))
      (should-not (emrs-dirdiff-test--refused-p #'emrs-dirdiff-delete "l"))
      (should-not (file-attributes (concat b "/l"))))))

;;;; Entries of which one side is not known

(defun emrs-dirdiff-test--delete-skipped-p (path)
  "Ask to delete PATH; non-nil when it was skipped and compare again advised."
  (puthash path t emrs-dirdiff--marks)
  (emrs-dirdiff-test--answering t ?a
    (emrs-dirdiff-delete)
    (clrhash emrs-dirdiff--marks)
    (seq-some (lambda (m)
                (string-match-p (format "\\`Delete: 0 of 1 done; skipped, %s (.*); press g" path) m))
              emrs-dirdiff-test--messages)))

(ert-deftest emrs-dirdiff-test-delete-needs-the-other-side ()
  "A one-sided entry is deleted only when the other side is there without it."
  (emrs-dirdiff-test--with-trees (root a b buffer)
      (progn
        (emrs-dirdiff-test--put a "x" "only copy")
        (emrs-dirdiff-test--put a "sub/y" "only copy")
        (emrs-dirdiff-test--put a "sub/same" "s")
        (emrs-dirdiff-test--put b "sub/same" "s"))
    (with-current-buffer buffer
      ;; It has appeared there.
      (emrs-dirdiff-test--put b "x" "other")
      (should (emrs-dirdiff-test--delete-skipped-p "x"))
      (delete-file (concat b "/x"))
      ;; Its directory there cannot be read.
      (unless (zerop (user-uid))
        (set-file-modes (concat b "/sub") #o000)
        (should (emrs-dirdiff-test--delete-skipped-p "sub/y"))
        (set-file-modes (concat b "/sub") #o755))
      ;; Its directory there became a link.
      (rename-file (concat b "/sub") (concat root "/moved"))
      (make-symbolic-link (concat root "/moved") (concat b "/sub"))
      (should (emrs-dirdiff-test--delete-skipped-p "sub/y"))
      (delete-file (concat b "/sub"))
      (rename-file (concat root "/moved") (concat b "/sub"))
      ;; The root is gone, is a file, or is another directory: what an
      ;; unmounted disk leaves.
      (rename-file b (concat root "/unmounted"))
      (should (emrs-dirdiff-test--delete-skipped-p "x"))
      (emrs-dirdiff-test--put root "b" "file")
      (should (emrs-dirdiff-test--delete-skipped-p "x"))
      (delete-file b)
      (make-directory b)
      (should (emrs-dirdiff-test--delete-skipped-p "x"))
      (delete-directory b)
      (rename-file (concat root "/unmounted") b)
      (should (file-exists-p (concat a "/x")))
      (should (file-exists-p (concat a "/sub/y")))
      ;; Everything is as the comparison saw it.
      (should-not (emrs-dirdiff-test--delete-skipped-p "x"))
      (should-not (file-exists-p (concat a "/x"))))))

(ert-deftest emrs-dirdiff-test-rescan-with-root-gone-deletes-nothing ()
  "An entry compared again while a root is gone cannot be deleted."
  (emrs-dirdiff-test--with-fixture (root a b buffer)
    (rename-file b (concat root "/unmounted"))
    (with-current-buffer buffer
      (emrs-dirdiff--rescan-paths '("changed.txt"))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (puthash "changed.txt" t emrs-dirdiff--marks)
      (emrs-dirdiff-test--answering t ?a
        (emrs-dirdiff-delete))
      (should (file-exists-p (concat a "/changed.txt"))))))

(ert-deftest emrs-dirdiff-test-unread-directory-refused ()
  "A directory whose listing failed as a whole is not taken for one read in
part because an entry below it was compared again."
  (with-temp-buffer
    (emrs-dirdiff-mode)
    (setq emrs-dirdiff--a "/nonexistent/emrs-dirdiff/a/"
          emrs-dirdiff--b "/nonexistent/emrs-dirdiff/b/"
          emrs-dirdiff--state 'done)
    (dolist (item '((:path "bad" :kind "dir" :status "error"
                     :a (:size 0 :mtime 1.0) :b (:size 0 :mtime 1.0)
                     :message "Permission denied")
                    (:path "" :kind "dir" :status "done" :same 0)
                    (:path "bad/x" :kind "file" :status "changed"
                     :a (:size 1 :mtime 1.0) :b (:size 2 :mtime 1.0))))
      (emrs-dirdiff--model-add item))
    (emrs-dirdiff--redraw)
    (emrs-dirdiff-test--goto "bad")
    (emrs-dirdiff-test--answering nil ?a
      (emrs-dirdiff-delete)
      (should-not emrs-dirdiff-test--prompts)
      (should (equal emrs-dirdiff-test--messages
                     '("Nothing to delete: bad (could not be compared)"))))
    (emrs-dirdiff-test--answering nil ?a
      (emrs-dirdiff-copy-a-to-b)
      (should-not emrs-dirdiff-test--prompts)
      (should (equal emrs-dirdiff-test--messages
                     '("Nothing to copy A → B: bad (could not be compared)"))))))

(ert-deftest emrs-dirdiff-test-delete-refuses-partly-known-directory ()
  "A directory is not deleted when something in it could not be compared.
The items are those of a listing that broke off."
  (with-temp-buffer
    (emrs-dirdiff-mode)
    (setq emrs-dirdiff--a "/nonexistent/emrs-dirdiff/a/"
          emrs-dirdiff--b "/nonexistent/emrs-dirdiff/b/"
          emrs-dirdiff--state 'done)
    (dolist (item '((:path "top/sub" :kind "dir" :status "error"
                     :a (:size 0 :mtime 1.0) :b (:size 0 :mtime 1.0)
                     :message "some entries could not be read: I/O error")
                    (:path "top/sub/dir" :status "error" :a (:size 0 :mtime 1.0)
                     :message "cannot tell whether it is in B: I/O error")
                    (:path "top/sub/x" :kind "file" :status "changed"
                     :a (:size 1 :mtime 1.0) :b (:size 2 :mtime 1.0))
                    (:path "top/sub" :kind "dir" :status "done" :same 0)
                    (:path "top" :kind "dir" :status "done" :same 0)
                    (:path "" :kind "dir" :status "done" :same 0)))
      (emrs-dirdiff--model-add item))
    (emrs-dirdiff--redraw)
    (should (equal (emrs-dirdiff-test--body (current-buffer))
                   '("M  ▾ top/                   1 changed, 2 errors"
                     "!    ▾ sub/                 some entries could not be read: I/O error"
                     "!        dir                cannot tell whether it is in B: I/O error"
                     "M        x                  1 → 2")))
    (pcase-dolist (`(,path . ,reason)
                   '(("top/sub" . "it could be read only in part")
                     ("top/sub/dir" . "could not be compared")
                     ("top" . "top/sub in it could not be compared")))
      (emrs-dirdiff-test--goto path)
      (emrs-dirdiff-test--answering nil ?a
        (emrs-dirdiff-delete)
        (should-not emrs-dirdiff-test--prompts)
        (should (equal emrs-dirdiff-test--messages
                       (list (format "Nothing to delete: %s (%s)" path reason))))))
    ;; What was compared in it can be copied; the rest is named.
    (emrs-dirdiff-test--goto "top")
    (emrs-dirdiff-test--answering nil nil
      (emrs-dirdiff-copy-a-to-b)
      (should (equal emrs-dirdiff-test--prompts
                     '("Copy 1 entry A → B: 1 file overwritten:\n  top/sub/x (overwrite)\nLeft out: top/sub (some entries could not be read: I/O error), top/sub/dir (could not be compared)\nProceed? "))))))

;;;; Copies are made beside the target, then put in its place

(defun emrs-dirdiff-test--tree-state (dir)
  "Everything in DIR: (NAME KIND SIZE MTIME MODES CONTENTS) by relative name.
Two equal states mean that DIR was left as it was."
  (mapcar (lambda (file)
            (let ((attrs (file-attributes file)))
              (list (file-relative-name file dir)
                    (car attrs)
                    (file-attribute-modification-time attrs)
                    (file-attribute-modes attrs)
                    (and (file-regular-p file) (not (car attrs))
                         (emrs-dirdiff-test--read file)))))
          (sort (directory-files-recursively dir "" t) #'string<)))

(defmacro emrs-dirdiff-test--quitting-after (n &rest body)
  "Run BODY; the user presses \\`C-g' when `copy-file' ran N times.
The copies are made for real, and Emacs itself raises the quit, at the
next point where it looks for one.  Return `quit' when BODY was quit."
  (declare (indent 1))
  `(let* ((copies 0)
          (press (lambda (&rest _)
                   (when (= (cl-incf copies) ,n) (setq quit-flag t)))))
     (unwind-protect
         (condition-case nil
             (progn (advice-add 'copy-file :after press)
                    ,@body)
           (quit 'quit))
       (advice-remove 'copy-file press))))

(ert-deftest emrs-dirdiff-test-replace-fails-target-stays ()
  "A replacement whose source cannot be read leaves the target as it was."
  (skip-unless (not (zerop (user-uid))))
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (emrs-dirdiff-test--put a "k" "file")
        (emrs-dirdiff-test--put b "k/inner/deep" "precious")
        (emrs-dirdiff-test--put a "d/one" "1")
        (emrs-dirdiff-test--put a "d/two" "2")
        (emrs-dirdiff-test--put b "d" "precious too"))
    (let ((before (emrs-dirdiff-test--tree-state b)))
      (set-file-modes (concat a "/k") #o000)
      (set-file-modes (concat a "/d/two") #o000)
      (with-current-buffer buffer
        (dolist (path '("k" "d"))
          (emrs-dirdiff-test--goto path)
          (emrs-dirdiff-test--answering t nil
            (emrs-dirdiff-copy-a-to-b)
            (should (string-match-p (format "\\`Copy A → B failed on %s: .*; 0 of 1 done\\'" path)
                                    (cadr (car emrs-dirdiff-test--warnings)))))
          (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
          (should (equal (emrs-dirdiff-test--tree-state b) before)))))))

(ert-deftest emrs-dirdiff-test-quit-during-copy-leaves-targets ()
  "`C-g' during a copy leaves the target as it was and nothing beside it."
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (emrs-dirdiff-test--put a "k/one" "1")
        (emrs-dirdiff-test--put a "k/sub/two" "2")
        (emrs-dirdiff-test--put a "k/sub/three" "3")
        (emrs-dirdiff-test--put b "k" "precious")
        (emrs-dirdiff-test--put a "f" "new contents")
        (emrs-dirdiff-test--put b "f" "old")
        (emrs-dirdiff-test--put a "n/one" "1")
        (emrs-dirdiff-test--put a "n/two" "2")
        ;; Not writable: clearing it up needs more than a plain delete.
        (set-file-modes (concat a "/k/sub") #o555))
    (let ((before (emrs-dirdiff-test--tree-state b)))
      (with-current-buffer buffer
        (pcase-dolist (`(,path . ,copies) '(("k" . 3) ("f" . 1) ("n" . 1)))
          (emrs-dirdiff-test--goto path)
          (emrs-dirdiff-test--answering t nil
            (should (eq (emrs-dirdiff-test--quitting-after copies
                          (emrs-dirdiff-copy-a-to-b))
                        'quit))
            (should (member "Copy A → B interrupted: 0 of 1 done" emrs-dirdiff-test--messages))
            (should-not emrs-dirdiff-test--warnings))
          (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
          (should (equal (emrs-dirdiff-test--tree-state b) before)))))))

(ert-deftest emrs-dirdiff-test-quit-while-replacing-finishes-the-entry ()
  "`C-g' while a finished copy is put in place waits until that is done."
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (dolist (name '("k1" "k2"))
        (emrs-dirdiff-test--put a name "file")
        (emrs-dirdiff-test--put b (concat name "/inner") "dir"))
    (with-current-buffer buffer
      (dolist (path '("k1" "k2")) (puthash path t emrs-dirdiff--marks))
      (let ((press (lambda (&rest _) (setq quit-flag t))))
        (emrs-dirdiff-test--answering t nil
          (unwind-protect
              (should (eq (condition-case nil
                              (progn (advice-add 'rename-file :after press)
                                     (emrs-dirdiff-copy-a-to-b))
                            (quit 'quit))
                          'quit))
            (advice-remove 'rename-file press))
          (should (member "Copy A → B interrupted: 1 of 2 done" emrs-dirdiff-test--messages))))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should (equal (emrs-dirdiff-test--names b) '("k1" "k2")))
      (should (equal (emrs-dirdiff-test--read (concat b "/k1")) "file"))
      (should (equal (emrs-dirdiff-test--read (concat b "/k2/inner")) "dir")))))

(ert-deftest emrs-dirdiff-test-failed-copy-of-directory-leaves-nothing ()
  "An unreadable file in a one-sided directory: no half copy stays behind."
  (skip-unless (not (zerop (user-uid))))
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (emrs-dirdiff-test--put a "new/a" "1")
        (emrs-dirdiff-test--put a "new/sub/b" "2")
        (emrs-dirdiff-test--put a "new/z" "3")
        (set-file-modes (concat a "/new/sub") #o555)
        (set-file-modes (concat a "/new/z") #o000))
    (with-current-buffer buffer
      (emrs-dirdiff-test--goto "new")
      (emrs-dirdiff-test--answering t nil
        (emrs-dirdiff-copy-a-to-b)
        (should (= (length emrs-dirdiff-test--warnings) 1)))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should-not (emrs-dirdiff-test--names b)))))

(ert-deftest emrs-dirdiff-test-copy-directory-skips-special-files ()
  "A FIFO in a one-sided directory is left out and named; the rest is
copied with its modes, times and links."
  (skip-unless (executable-find "mkfifo"))
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (emrs-dirdiff-test--put a "new/run" "#!/bin/sh\n")
        (emrs-dirdiff-test--put a "new/sub/shared" "s")
        (emrs-dirdiff-test--put a "new/zz" "z")
        (make-symbolic-link "../nowhere" (concat a "/new/link"))
        (should (zerop (call-process "mkfifo" nil nil nil (concat a "/new/sub/pipe"))))
        (set-file-modes (concat a "/new/run") #o775)
        (set-file-modes (concat a "/new/sub/shared") #o666)
        (dolist (name '("run" "sub/shared" "zz" "sub"))
          (set-file-times (concat a "/new/" name) 1600000000))
        (set-file-modes (concat a "/new/sub") #o750))
    (with-current-buffer buffer
      (emrs-dirdiff-test--goto "new")
      (emrs-dirdiff-test--answering t nil
        ;; The modes must not depend on the umask.
        (with-file-modes #o700
          (emrs-dirdiff-copy-a-to-b))
        (should-not emrs-dirdiff-test--warnings)
        (should (equal emrs-dirdiff-test--messages
                       '("Copy A → B: 1 of 1 done; left out, new/sub/pipe (a special file)"))))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should (equal (emrs-dirdiff-test--names b) '("new")))
      (should (equal (emrs-dirdiff-test--names (concat b "/new")) '("link" "run" "sub" "zz")))
      (should (equal (emrs-dirdiff-test--names (concat b "/new/sub")) '("shared")))
      (should (equal (file-symlink-p (concat b "/new/link")) "../nowhere"))
      (dolist (name '("run" "sub" "sub/shared" "zz"))
        (let ((from (file-attributes (concat a "/new/" name)))
              (to (file-attributes (concat b "/new/" name))))
          (should (equal (file-attribute-modes to) (file-attribute-modes from)))
          (should (time-equal-p (file-attribute-modification-time to)
                                (file-attribute-modification-time from)))))
      ;; What was left out shows as the only difference.
      (should (equal (hash-table-keys emrs-dirdiff--items) '("new/sub/pipe"))))))

(ert-deftest emrs-dirdiff-test-overwrite-leaves-hard-links ()
  "Overwriting a file does not change other hard links to the old one."
  (emrs-dirdiff-test--with-trees (root a b buffer)
      (progn
        (emrs-dirdiff-test--put a "f" "from a, longer")
        (set-file-modes (concat a "/f") #o750)
        (set-file-times (concat a "/f") 1600000000)
        (emrs-dirdiff-test--put root "backup/f" "from b")
        (add-name-to-file (concat root "/backup/f") (concat b "/f")))
    (with-current-buffer buffer
      (emrs-dirdiff-test--goto "f")
      (emrs-dirdiff-test--answering t nil
        (emrs-dirdiff-copy-a-to-b)
        (should (member "Copy A → B: 1 of 1 done" emrs-dirdiff-test--messages)))
      (should (equal (emrs-dirdiff-test--read (concat root "/backup/f")) "from b"))
      (should (equal (emrs-dirdiff-test--read (concat b "/f")) "from a, longer"))
      ;; Mode bits and time are those of the source, as `copy-file' keeps them.
      (should (= (file-modes (concat b "/f")) #o750))
      (should (time-equal-p (file-attribute-modification-time (file-attributes (concat b "/f")))
                            1600000000))
      (should (equal (emrs-dirdiff-test--names b) '("f"))))))

(ert-deftest emrs-dirdiff-test-overwrite-keeps-group ()
  "An overwritten file keeps its group, as when it was written in place."
  (let* ((gid-of (lambda (file) (file-attribute-group-id (file-attributes file 'integer))))
         (other (car (remove (group-gid)
                             (mapcar #'string-to-number
                                     (split-string (shell-command-to-string "id -G")))))))
    (skip-unless other)
    (emrs-dirdiff-test--with-trees (_root a b buffer)
        (progn
          (emrs-dirdiff-test--put a "f" "from a, longer")
          (set-file-modes (concat a "/f") #o640)
          (emrs-dirdiff-test--put b "f" "from b")
          (should (zerop (call-process "chgrp" nil nil nil (number-to-string other)
                                       (concat b "/f")))))
      (with-current-buffer buffer
        (emrs-dirdiff-test--goto "f")
        (emrs-dirdiff-test--answering t nil
          (emrs-dirdiff-copy-a-to-b)
          (should-not emrs-dirdiff-test--warnings))
        (should (equal (emrs-dirdiff-test--read (concat b "/f")) "from a, longer"))
        (should (= (funcall gid-of (concat b "/f")) other))
        (should (= (file-modes (concat b "/f")) #o640))
        (should (equal (emrs-dirdiff-test--names b) '("f")))))))

(ert-deftest emrs-dirdiff-test-overwrite-respects-read-only ()
  "A write-protected target file is still not overwritten."
  (skip-unless (not (zerop (user-uid))))
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (emrs-dirdiff-test--put a "f" "from a, longer")
        (emrs-dirdiff-test--put b "f" "from b")
        (set-file-modes (concat b "/f") #o444))
    (with-current-buffer buffer
      (emrs-dirdiff-test--goto "f")
      (emrs-dirdiff-test--answering t nil
        (emrs-dirdiff-copy-a-to-b)
        (should (= (length emrs-dirdiff-test--warnings) 1)))
      (should (equal (emrs-dirdiff-test--read (concat b "/f")) "from b"))
      (should (equal (emrs-dirdiff-test--names b) '("f"))))))

(ert-deftest emrs-dirdiff-test-replace-undeletable-target-stays ()
  "A directory that cannot be deleted whole is not replaced, and stays whole."
  (skip-unless (not (zerop (user-uid))))
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (emrs-dirdiff-test--put a "k" "file")
        (emrs-dirdiff-test--put b "k/a" "precious")
        (emrs-dirdiff-test--put b "k/locked/f" "precious")
        (set-file-modes (concat b "/k/locked") #o555))
    (let ((before (emrs-dirdiff-test--tree-state b)))
      (with-current-buffer buffer
        (emrs-dirdiff-test--goto "k")
        (emrs-dirdiff-test--answering t nil
          (emrs-dirdiff-copy-a-to-b)
          (should (string-match-p "k/locked" (cadr (car emrs-dirdiff-test--warnings)))))
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
        (should (equal (emrs-dirdiff-test--tree-state b) before))))))

(ert-deftest emrs-dirdiff-test-target-changed-during-copy-stays ()
  "A target that another program changes while the copy is made is kept."
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (emrs-dirdiff-test--put a "f" "from A")
        (emrs-dirdiff-test--put b "f" "old"))
    (with-current-buffer buffer
      (emrs-dirdiff-test--goto "f")
      (let ((change (lambda (&rest _)
                      (emrs-dirdiff-test--put b "f" "written meanwhile"))))
        (emrs-dirdiff-test--answering t nil
          (unwind-protect
              (progn (advice-add 'copy-file :after change)
                     (emrs-dirdiff-copy-a-to-b))
            (advice-remove 'copy-file change))
          (should (string-match-p "Not finished: .*changed since the comparison"
                                  (cadr (car emrs-dirdiff-test--warnings))))))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should (equal (emrs-dirdiff-test--read (concat b "/f")) "written meanwhile"))
      (should (equal (emrs-dirdiff-test--names b) '("f"))))))

(ert-deftest emrs-dirdiff-test-failed-replace-moves-target-back ()
  "Without the trash, a copy that cannot be put in place leaves the target."
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (emrs-dirdiff-test--put a "k" "file")
        (emrs-dirdiff-test--put b "k/inner" "old dir"))
    (let ((before (emrs-dirdiff-test--tree-state b)))
      (with-current-buffer buffer
        (emrs-dirdiff-test--goto "k")
        (emrs-dirdiff-test--answering t nil
          (emrs-dirdiff-test--with-failing-rename
           (concat b "/k") #'emrs-dirdiff-copy-a-to-b)
          (should (string-match-p "No space left" (cadr (car emrs-dirdiff-test--warnings)))))
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
        (should (equal (emrs-dirdiff-test--tree-state b) before))))))

(ert-deftest emrs-dirdiff-test-delete-undeletable-directory-stays ()
  "`D' leaves a directory that cannot be deleted whole as it is."
  (skip-unless (not (zerop (user-uid))))
  (emrs-dirdiff-test--with-trees (_root a _b buffer)
      (progn
        (emrs-dirdiff-test--put a "d/a" "precious")
        (emrs-dirdiff-test--put a "d/locked/f" "precious")
        (set-file-modes (concat a "/d/locked") #o555))
    (let ((before (emrs-dirdiff-test--tree-state a)))
      (with-current-buffer buffer
        (emrs-dirdiff-test--goto "d")
        (emrs-dirdiff-test--answering t nil
          (emrs-dirdiff-delete)
          (should (string-match-p "d/locked" (cadr (car emrs-dirdiff-test--warnings)))))
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
        (should (equal (emrs-dirdiff-test--tree-state a) before))))))

(ert-deftest emrs-dirdiff-test-delete-in-write-protected-parent ()
  "A directory whose parent is write-protected is not emptied by `D'."
  (skip-unless (not (zerop (user-uid))))
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (emrs-dirdiff-test--put a "p/d/f" "precious")
        (emrs-dirdiff-test--put a "p/d/sub/g" "precious")
        (emrs-dirdiff-test--put b "p/other" "x")
        (set-file-modes (concat a "/p") #o555))
    (let ((before (emrs-dirdiff-test--tree-state a)))
      (with-current-buffer buffer
        (emrs-dirdiff-test--goto "p/d")
        (emrs-dirdiff-test--answering t nil
          (emrs-dirdiff-delete)
          (should (string-match-p "Permission denied"
                                  (cadr (car emrs-dirdiff-test--warnings)))))
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
        (should (equal (emrs-dirdiff-test--tree-state a) before))))))

(ert-deftest emrs-dirdiff-test-trash ()
  "With `delete-by-moving-to-trash', replaced and deleted entries go to
the trash under their own names; copies in the making do not."
  (emrs-dirdiff-test--with-trees (root a b buffer)
      (progn
        (emrs-dirdiff-test--put a "k" "file")
        (emrs-dirdiff-test--put b "k/inner" "old dir")
        (emrs-dirdiff-test--put a "l/new" "dir")
        (emrs-dirdiff-test--put b "l" "old file")
        (emrs-dirdiff-test--put b "gone/x" "x")
        (emrs-dirdiff-test--put a "bad" "unreadable")
        (emrs-dirdiff-test--put b "bad/inner" "stays"))
    (let ((trash (concat root "/trash")))
      (with-current-buffer buffer
        (dolist (path '("k" "l")) (puthash path t emrs-dirdiff--marks))
        (emrs-dirdiff-test--answering t nil
          (let ((delete-by-moving-to-trash t) (trash-directory trash))
            (emrs-dirdiff-copy-a-to-b)))
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
        (should (equal (emrs-dirdiff-test--read (concat b "/k")) "file"))
        (should (equal (emrs-dirdiff-test--read (concat b "/l/new")) "dir"))
        (should (equal (emrs-dirdiff-test--names trash) '("k" "l")))
        (should (equal (emrs-dirdiff-test--read (concat trash "/k/inner")) "old dir"))
        (should (equal (emrs-dirdiff-test--read (concat trash "/l")) "old file"))
        (emrs-dirdiff-test--goto "gone")
        (emrs-dirdiff-test--answering t nil
          (let ((delete-by-moving-to-trash t) (trash-directory trash))
            (emrs-dirdiff-delete)))
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
        (should (equal (emrs-dirdiff-test--names trash) '("gone" "k" "l")))
        ;; A copy that fails puts nothing in the trash.
        (unless (zerop (user-uid))
          (set-file-modes (concat a "/bad") #o000)
          (emrs-dirdiff-test--goto "bad")
          (emrs-dirdiff-test--answering t nil
            (let ((delete-by-moving-to-trash t) (trash-directory trash))
              (emrs-dirdiff-copy-a-to-b)
              (should emrs-dirdiff-test--warnings)))
          (should (equal (emrs-dirdiff-test--names trash) '("gone" "k" "l")))
          (should (equal (emrs-dirdiff-test--names b) '("bad" "k" "l"))))))))

(defun emrs-dirdiff-test--act-with-trash (path trash command)
  "Run COMMAND on PATH with TRASH as `trash-directory'; return the warning."
  (emrs-dirdiff-test--goto path)
  (emrs-dirdiff-test--answering t nil
    (let ((delete-by-moving-to-trash t) (trash-directory trash))
      (funcall command))
    (cadr (car emrs-dirdiff-test--warnings))))

(ert-deftest emrs-dirdiff-test-trash-on-another-device ()
  "A directory that cannot be moved whole to a trash elsewhere stays whole."
  (skip-unless (not (zerop (user-uid))))
  (skip-unless (and (file-accessible-directory-p "/dev/shm")
                    (file-writable-p "/dev/shm")
                    (/= (file-attribute-device-number (file-attributes "/dev/shm"))
                        (file-attribute-device-number
                         (file-attributes temporary-file-directory)))))
  (let ((far (make-temp-file "/dev/shm/emrs-dirdiff-trash" t)))
    (unwind-protect
        (emrs-dirdiff-test--with-trees (root a b buffer)
            (progn
              (emrs-dirdiff-test--put a "k" "file")
              (dolist (name '("k/a" "k/z" "k/locked/f" "only/a" "only/locked/f"))
                (emrs-dirdiff-test--put b name "precious"))
              (dolist (name '("k/locked" "only/locked"))
                (set-file-modes (concat b "/" name) #o555)))
          (let ((before (emrs-dirdiff-test--tree-state b))
                ;; It does not exist yet.
                (trash (concat far "/new/trash")))
            (with-current-buffer buffer
              (should (string-match-p
                       "k/locked: Permission denied"
                       (emrs-dirdiff-test--act-with-trash "k" trash #'emrs-dirdiff-copy-a-to-b)))
              (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
              (should (string-match-p
                       "only/locked: Permission denied"
                       (emrs-dirdiff-test--act-with-trash "only" trash #'emrs-dirdiff-delete)))
              (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
              (should (equal (emrs-dirdiff-test--tree-state b) before))
              (should-not (file-exists-p trash))
              ;; A trash on the same device takes them as they are.
              (let ((near (concat root "/trash")))
                (should-not (emrs-dirdiff-test--act-with-trash
                             "only" near #'emrs-dirdiff-delete))
                (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
                (should (equal (emrs-dirdiff-test--names near) '("only")))
                (should (equal (emrs-dirdiff-test--names b) '("k")))))))
      (emrs-dirdiff-test--delete-tree far))))

(ert-deftest emrs-dirdiff-test-trash-holding-the-same-name ()
  "Emacs copies a directory to a trash that has one of its name already."
  (skip-unless (not (or (zerop (user-uid)) (fboundp 'system-move-file-to-trash))))
  (emrs-dirdiff-test--with-trees (root _a b buffer)
      (progn
        (emrs-dirdiff-test--put b "only/a" "precious")
        (emrs-dirdiff-test--put b "only/locked/f" "precious")
        (set-file-modes (concat b "/only/locked") #o555))
    (let ((before (emrs-dirdiff-test--tree-state b))
          (process-environment (cons (concat "XDG_DATA_HOME=" root) process-environment)))
      (emrs-dirdiff-test--put (concat root "/Trash/files") "only/x" "older")
      (with-current-buffer buffer
        (should (string-match-p
                 "only/locked: Permission denied"
                 (emrs-dirdiff-test--act-with-trash "only" nil #'emrs-dirdiff-delete)))
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
        (should (equal (emrs-dirdiff-test--tree-state b) before))))))

(ert-deftest emrs-dirdiff-test-trash-that-fails-half-way ()
  "The error says where everything is when a move to the trash ends half way."
  (emrs-dirdiff-test--with-trees (root a b buffer)
      (progn
        (emrs-dirdiff-test--put a "k" "file")
        (dolist (name '("k/a" "k/z" "only/a" "only/z" "stopped/a" "stopped/z"))
          (emrs-dirdiff-test--put b name "precious")))
    (let* ((trash (concat root "/trash"))
           (ending (lambda () (signal 'file-error '("Removing" "Input/output error" "z"))))
           ;; As between two file systems: a copy, then a deletion.
           (move (lambda (file)
                   (make-directory trash t)
                   (copy-directory file (concat trash "/") t)
                   (let ((delete-by-moving-to-trash nil))
                     (delete-file (concat (directory-file-name file) "/a")))
                   (funcall ending)))
           (text nil))
      (cl-letf (((symbol-function 'move-file-to-trash) move))
        (with-current-buffer buffer
          (setq text (emrs-dirdiff-test--act-with-trash "k" trash #'emrs-dirdiff-copy-a-to-b))
          (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
          (should (string-match-p "Input/output error" text))
          (should (string-search trash text))
          ;; The new entry is in place, the rest of the old one is named.
          (should (equal (emrs-dirdiff-test--read (concat b "/k")) "file"))
          (should (string-match "\\(/[^ ]*/\\.emrs-dirdiff-[^/ ]+/k\\)\\b" text))
          (should (equal (emrs-dirdiff-test--names (match-string 1 text)) '("z")))
          (should (equal (emrs-dirdiff-test--names (concat trash "/k")) '("a" "z")))
          (setq text (emrs-dirdiff-test--act-with-trash "only" trash #'emrs-dirdiff-delete))
          (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
          (should (string-match-p "Input/output error" text))
          (should (string-search trash text))
          (should (string-search (concat b "/only") text))
          ;; A quit half way says it too.
          (setq ending (lambda () (signal 'quit nil))
                text (emrs-dirdiff-test--act-with-trash "stopped" trash #'emrs-dirdiff-delete))
          (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
          (should (string-search trash text))
          (should (string-search (concat b "/stopped") text)))))))

(ert-deftest emrs-dirdiff-test-trash-odd-names ()
  "Entries with names that mean something to Emacs are replaced and trashed."
  (emrs-dirdiff-test--with-trees (root a b buffer)
      (dolist (name '("$HOME" "~"))
        (emrs-dirdiff-test--put a name "file")
        (emrs-dirdiff-test--put b (concat name "/inner") "old dir"))
    ;; Never the real home directory, whatever the code makes of the names.
    (let* ((home (concat root "/home"))
           (process-environment (cons (concat "HOME=" home) process-environment))
           (abbreviated-home-dir nil)
           (trash (concat root "/trash")))
      (make-directory home)
      (with-current-buffer buffer
        (dolist (name '("$HOME" "~")) (puthash name t emrs-dirdiff--marks))
        (emrs-dirdiff-test--answering t nil
          (let ((delete-by-moving-to-trash t) (trash-directory trash))
            (emrs-dirdiff-copy-a-to-b))
          (should-not emrs-dirdiff-test--warnings))
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
        (should (equal (emrs-dirdiff-test--names b) '("$HOME" "~")))
        (should (equal (emrs-dirdiff-test--names trash) '("$HOME" "~")))
        (should-not (emrs-dirdiff-test--names home))
        (should (equal (emrs-dirdiff-test--read (concat b "/~")) "file"))))))

(ert-deftest emrs-dirdiff-test-file-names-below-the-file-system-root ()
  "An entry of / is not taken for a quoted or a remote file name."
  (with-temp-buffer
    (setq-local emrs-dirdiff--a "/")
    (dolist (name '(":x" "ssh:host:x"))
      (let ((file (emrs-dirdiff--file name 'a)))
        (should-not (file-remote-p file))
        (should (equal (file-name-unquote file t) (concat "/" name)))
        (should (equal (file-name-nondirectory file) name))
        (should-not (file-attributes file))))
    (should (file-remote-p "/ssh:nohost.invalid:/tmp"))
    (should (equal (emrs-dirdiff--file "etc/a:b" 'a) "/etc/a:b"))))

(defun emrs-dirdiff-test--with-failing-rename (dst function)
  "Call FUNCTION while the first `rename-file' onto DST signals an error."
  (let* ((failed nil)
         (fail (lambda (_file newname &rest _)
                 (when (and (not failed) (equal newname dst))
                   (setq failed t)
                   (signal 'file-error (list "Renaming" "No space left on device" newname))))))
    (unwind-protect
        (progn (advice-add 'rename-file :before fail)
               (funcall function))
      (advice-remove 'rename-file fail))
    (should failed)))

(ert-deftest emrs-dirdiff-test-trash-failed-replace-keeps-target ()
  "With the trash on, a copy that cannot be put in place leaves the target."
  (emrs-dirdiff-test--with-trees (root a b buffer)
      (progn
        (emrs-dirdiff-test--put a "k" "file")
        (emrs-dirdiff-test--put b "k/inner" "old dir"))
    (let ((before (emrs-dirdiff-test--tree-state b))
          (trash (concat root "/trash")))
      (with-current-buffer buffer
        (emrs-dirdiff-test--goto "k")
        (emrs-dirdiff-test--answering t nil
          (let ((delete-by-moving-to-trash t) (trash-directory trash))
            (emrs-dirdiff-test--with-failing-rename
             (concat b "/k") #'emrs-dirdiff-copy-a-to-b))
          (should (string-match-p "No space left" (cadr (car emrs-dirdiff-test--warnings)))))
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
        (should (equal (emrs-dirdiff-test--tree-state b) before))
        (should-not (file-exists-p (concat trash "/k")))))))

(ert-deftest emrs-dirdiff-test-trash-that-fails-keeps-target ()
  "When the old target cannot go to the trash, it is not replaced."
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (progn
        (emrs-dirdiff-test--put a "k" "file")
        (emrs-dirdiff-test--put b "k/inner" "old dir"))
    (let ((before (emrs-dirdiff-test--tree-state b))
          (asked nil))
      (with-current-buffer buffer
        (emrs-dirdiff-test--goto "k")
        (emrs-dirdiff-test--answering t nil
          (let ((delete-by-moving-to-trash t))
            (cl-letf (((symbol-function 'move-file-to-trash)
                       (lambda (file)
                         (push (file-name-nondirectory (directory-file-name file)) asked)
                         (error "No trash here"))))
              (emrs-dirdiff-copy-a-to-b)))
          (should (string-match-p "No trash here" (cadr (car emrs-dirdiff-test--warnings)))))
        (should (equal asked '("k")))
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
        (should (equal (emrs-dirdiff-test--tree-state b) before))))))

;;;; Directories not compared to the end

(defmacro emrs-dirdiff-test--with-unfinished (vars &rest body)
  "Bind VARS (ROOT A B BUFFER) to trees for `emrs-dirdiff-test--cut-short'.
BODY runs after a comparison of them that finished.  In `open' nothing
differs, in `part' one file does; `done' is the same on both sides."
  (declare (indent 1))
  `(emrs-dirdiff-test--with-trees ,vars
       (progn
         (dolist (dir (list ,(nth 1 vars) ,(nth 2 vars)))
           (dolist (name '("open/sub/s" "open/t" "part/sub/s" "done/s"))
             (emrs-dirdiff-test--put dir name "same")))
         (emrs-dirdiff-test--put ,(nth 1 vars) "part/c" "1")
         (emrs-dirdiff-test--put ,(nth 2 vars) "part/c" "22"))
     (with-current-buffer ,(nth 3 vars)
       ,@body)))

(defun emrs-dirdiff-test--cut-short (status)
  "Compare everything again and end with STATUS before `open' and `part' do.
The items are given here, so the result does not depend on timing."
  (emrs-dirdiff--compare "")
  (emrs-dirdiff--cancel-stream)
  (dolist (item '((:path "done" :kind "dir" :status "done" :same 1)
                  (:path "open/sub" :kind "dir" :status "done" :same 1)
                  (:path "part/sub" :kind "dir" :status "done" :same 1)
                  (:path "part/c" :kind "file" :status "changed"
                         :a (:size 1 :mtime 1.0) :b (:size 2 :mtime 1.0))))
    (emrs-dirdiff--model-add item))
  (emrs-dirdiff--on-end status (and (eq status 'failed) '(:message "boom")))
  (emrs-dirdiff--redraw))

(defun emrs-dirdiff-test--row (path)
  "Return the line of PATH without properties and trailing blanks, or nil."
  (emrs-dirdiff--redraw)
  (when-let* ((pos (gethash path emrs-dirdiff--line-index)))
    (save-excursion
      (goto-char pos)
      (string-trim-right
       (buffer-substring-no-properties (point) (line-end-position))))))

(ert-deftest emrs-dirdiff-test-incomplete-rows ()
  "After a stop or a failure no unfinished directory looks same or finished."
  (emrs-dirdiff-test--with-unfinished (_root _a _b buffer)
    (dolist (status '(cancelled failed))
      (emrs-dirdiff-test--cut-short status)
      (should (string-match-p "\\`\\?  ▸ open/ +incomplete\\'"
                              (emrs-dirdiff-test--row "open")))
      (goto-char (gethash "open" emrs-dirdiff--line-index))
      (should (eq (get-text-property (point) 'face) 'emrs-dirdiff-incomplete))
      (should (string-match-p "\\`M +▾ part/ +1 changed so far\\'"
                              (emrs-dirdiff-test--row "part")))
      ;; Finished ones are as before.
      (should-not (emrs-dirdiff-test--row "done"))
      (emrs-dirdiff-toggle-same)
      (should (string-match-p "done/ +1 same\\'" (emrs-dirdiff-test--row "done")))
      (emrs-dirdiff-toggle-same))))

(ert-deftest emrs-dirdiff-test-incomplete-filters ()
  "A name filter keeps an unfinished directory it matches; a status filter
hides it, as it does errors."
  (emrs-dirdiff-test--with-unfinished (_root _a _b buffer)
    (emrs-dirdiff-test--cut-short 'cancelled)
    (emrs-dirdiff-filter-name "ope")
    (should (emrs-dirdiff-test--row "open"))
    (should-not (emrs-dirdiff-test--row "part"))
    (emrs-dirdiff-filter-name "")
    (emrs-dirdiff-cycle-status-filter)
    (should (emrs-dirdiff-test--row "part"))
    (should-not (emrs-dirdiff-test--row "open"))))

(ert-deftest emrs-dirdiff-test-incomplete-rescans ()
  "A finished rescan of a directory or above it makes it finished; one
inside it does not; a stopped one keeps what was there."
  (emrs-dirdiff-test--with-unfinished (_root _a _b buffer)
    (emrs-dirdiff-test--cut-short 'cancelled)
    (cl-flet ((rescan (path)
                (emrs-dirdiff--rescan-paths (list path))
                (should (eq (emrs-dirdiff-test--wait-done buffer) 'done)))
              (status (path) (emrs-dirdiff--status path)))
      ;; Inside.
      (dolist (path '("open/sub" "open/t"))
        (rescan path)
        (should (eq (status "open") 'incomplete)))
      ;; A stopped one of the directory itself.
      (emrs-dirdiff--rescan-paths '("open"))
      (emrs-dirdiff-stop)
      (should (eq (status "open") 'incomplete))
      ;; The directory itself.
      (rescan "open")
      (should (eq (status "open") 'same))
      (should (eq (status "part") 'changed))
      (should (string-suffix-p "so far" (emrs-dirdiff-test--row "part")))
      (rescan "part")
      (should (string-suffix-p "1 changed" (emrs-dirdiff-test--row "part")))
      ;; A stopped rescan after that keeps the finished results.
      (emrs-dirdiff--rescan-paths '("open"))
      (emrs-dirdiff-stop)
      (should (eq (status "open") 'same))
      ;; Everything, after a stop.
      (emrs-dirdiff-test--cut-short 'cancelled)
      (should (eq (status "open") 'incomplete))
      (emrs-dirdiff-rescan)
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should (eq (status "open") 'same))
      (should (string-suffix-p "1 changed" (emrs-dirdiff-test--row "part"))))))

;; A directory with no finished subdirectory is known from its entries
;; alone; a rescan that leaves none of them must not lose it.

(defmacro emrs-dirdiff-test--with-bare (vars files &rest body)
  "Bind VARS (ROOT A B BUFFER); each of FILES differs between A and B.
BODY runs after a comparison stopped with all of them found and no
directory finished."
  (declare (indent 2))
  `(emrs-dirdiff-test--with-trees ,vars
       (dolist (file ,files)
         (emrs-dirdiff-test--put ,(nth 1 vars) file "new\n")
         (emrs-dirdiff-test--put ,(nth 2 vars) file "old, longer\n"))
     (with-current-buffer ,(nth 3 vars)
       (emrs-dirdiff--compare "")
       (emrs-dirdiff--cancel-stream)
       (dolist (file ,files)
         (emrs-dirdiff--model-add
          (list :path file :kind "file" :status "changed"
                :a (list :size 4 :mtime (float-time (emrs-dirdiff-test--mtime
                                                     (concat ,(nth 1 vars) "/" file))))
                :b (list :size 12 :mtime (float-time (emrs-dirdiff-test--mtime
                                                      (concat ,(nth 2 vars) "/" file)))))))
       (emrs-dirdiff--on-end 'cancelled nil)
       (emrs-dirdiff--redraw)
       ,@body)))

(defun emrs-dirdiff-test--copy (path)
  "Copy PATH from A to B and wait for its rescan."
  (emrs-dirdiff-test--goto path)
  (emrs-dirdiff-test--answering t nil
    (emrs-dirdiff-copy-a-to-b)
    (should (equal (car emrs-dirdiff-test--messages) "Copy A → B: 1 of 1 done")))
  (should (eq (emrs-dirdiff-test--wait-done (current-buffer)) 'done)))

(defun emrs-dirdiff-test--incomplete-row-p (path)
  "Non-nil when PATH has a row that says it is incomplete."
  (string-match-p "\\`\\? +▸ .*/ +incomplete\\'"
                  (or (emrs-dirdiff-test--row path) "")))

(ert-deftest emrs-dirdiff-test-incomplete-kept-over-other-rescans ()
  "An unfinished directory whose differences are all resolved keeps its
row while others are compared again."
  (emrs-dirdiff-test--with-bare (_root _a _b buffer) '("p/c" "q/c" "r/c")
    (emrs-dirdiff-test--copy "p/c")
    (should (emrs-dirdiff-test--incomplete-row-p "p"))
    (emrs-dirdiff-test--copy "q/c")
    (should (emrs-dirdiff-test--incomplete-row-p "p"))
    (should (emrs-dirdiff-test--incomplete-row-p "q"))
    (emrs-dirdiff-test--copy "r/c")
    (dolist (path '("p" "q" "r"))
      (should (emrs-dirdiff-test--incomplete-row-p path)))
    ;; A name filter keeps them too.
    (emrs-dirdiff-filter-name "p")
    (should (emrs-dirdiff-test--incomplete-row-p "p"))
    (emrs-dirdiff-filter-name "")
    ;; Its own comparison to the end finishes it, one of everything all.
    (emrs-dirdiff--rescan-paths '("p"))
    (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
    (should-not (emrs-dirdiff-test--row "p"))
    (should (emrs-dirdiff-test--incomplete-row-p "q"))
    (emrs-dirdiff-rescan)
    (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
    (dolist (path '("q" "r"))
      (should-not (emrs-dirdiff-test--row path)))))

(ert-deftest emrs-dirdiff-test-incomplete-kept-over-stopped-rescan ()
  "A stopped rescan of an unfinished directory with nothing below leaves it."
  (emrs-dirdiff-test--with-bare (_root _a _b buffer) '("p/c")
    (emrs-dirdiff-test--copy "p/c")
    (dotimes (_ 2)
      (emrs-dirdiff-test--goto "p")
      (emrs-dirdiff-rescan '(4))
      (should (eq (emrs-dirdiff--status "p") 'comparing))
      (emrs-dirdiff-stop)
      (should (emrs-dirdiff-test--incomplete-row-p "p")))))

(ert-deftest emrs-dirdiff-test-incomplete-nested ()
  "Nested unfinished directories stay, unless a side no longer has them."
  (emrs-dirdiff-test--with-bare (_root a b buffer) '("p/s/t/c" "q/c")
    (cl-flet ((rescan (path)
                (emrs-dirdiff--rescan-paths (list path))
                (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))))
      (emrs-dirdiff-test--copy "p/s/t/c")
      (emrs-dirdiff-test--copy "q/c")
      (dolist (path '("p" "p/s" "p/s/t" "q"))
        (should (eq (emrs-dirdiff--status path) 'incomplete)))
      ;; A stopped one in the middle.
      (emrs-dirdiff--rescan-paths '("p/s"))
      (emrs-dirdiff-stop)
      (dolist (path '("p" "p/s" "p/s/t" "q"))
        (should (eq (emrs-dirdiff--status path) 'incomplete)))
      ;; Gone on both sides, with what was below it.
      (delete-directory (concat a "/p/s") t)
      (delete-directory (concat b "/p/s") t)
      (rescan "p/s")
      (dolist (path '("p/s" "p/s/t"))
        (should-not (emrs-dirdiff-test--row path)))
      (should (emrs-dirdiff-test--incomplete-row-p "p"))
      (rescan "q/c")
      (should-not (emrs-dirdiff-test--row "p/s"))
      ;; Gone on one side.
      (delete-directory (concat a "/q") t)
      (rescan "q")
      (should (eq (emrs-dirdiff--status "q") 'only-b))
      (should (emrs-dirdiff-test--incomplete-row-p "p")))))

(ert-deftest emrs-dirdiff-test-question-not-fully-compared ()
  "The question before deleting an unfinished directory says so; it can
still be deleted."
  (emrs-dirdiff-test--with-unfinished (_root a _b buffer)
    (emrs-dirdiff-test--cut-short 'cancelled)
    (cl-flet ((question ()
                (emrs-dirdiff-test--answering nil ?a
                  (emrs-dirdiff-delete)
                  (split-string (car emrs-dirdiff-test--prompts) "\n"))))
      (emrs-dirdiff-test--goto "open")
      (let ((lines (question)))
        (should (string-search ", 1 directory not fully compared" (nth 0 lines)))
        (should (string-prefix-p "  open (A; not fully compared" (nth 1 lines))))
      ;; Among marked entries; a finished one is not named so.
      (emrs-dirdiff-toggle-same)
      (dolist (path '("done" "open" "part"))
        (puthash path t emrs-dirdiff--marks))
      (let ((lines (question)))
        (should (string-search ", 2 directories not fully compared" (nth 0 lines)))
        (should-not (string-search "not fully" (nth 1 lines)))
        (should (string-search "not fully compared" (nth 2 lines)))
        (should (string-search "not fully compared" (nth 3 lines))))
      (clrhash emrs-dirdiff--marks)
      (emrs-dirdiff-test--goto "open")
      (emrs-dirdiff-test--answering t ?a (emrs-dirdiff-delete))
      (should-not (file-exists-p (concat a "/open")))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done)))))

;;;; Rescans, stopping and hidden buffers

(ert-deftest emrs-dirdiff-test-rescan-of-vanished-path ()
  "A path rescanned after it vanished or became identical leaves no line
behind; the parent's identical entries are fetched afresh after it."
  (emrs-dirdiff-test--with-fixture (_root a b buffer)
    (delete-file (concat a "/only-a.txt"))
    (emrs-dirdiff-test--put b "changed.txt" (emrs-dirdiff-test--read (concat a "/changed.txt")))
    (with-current-buffer buffer
      (emrs-dirdiff--rescan-paths '("only-a.txt"))
      (should emrs-dirdiff--stream)
      ;; Identical entries of the parent fetched while the rescan runs are stale.
      (let ((stale (list 'done)))
        (puthash "" stale emrs-dirdiff--same)
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
        (should-not (eq (gethash "" emrs-dirdiff--same) stale)))
      (should-not (gethash "only-a.txt" (gethash "" emrs-dirdiff--children)))
      (should-not emrs-dirdiff--rescan)
      (emrs-dirdiff--rescan-paths '("changed.txt"))
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should-not (gethash "changed.txt" emrs-dirdiff--items))
      (should-not (gethash "changed.txt" (gethash "" emrs-dirdiff--children)))
      (emrs-dirdiff-toggle-same)
      (should (emrs-dirdiff-test--wait
               (lambda () (eq (car (gethash "" emrs-dirdiff--same)) 'done))))
      (let ((paths (emrs-dirdiff-test--paths buffer)))
        (should-not (member "only-a.txt" paths))
        (should (= (cl-count "changed.txt" paths :test #'equal) 1))))))

(ert-deftest emrs-dirdiff-test-stop-clears-rescans ()
  "C-u g is refused while comparing; stopping drops the queued rescans."
  (let* ((root (make-temp-file "emrs-dirdiff-stopq" t))
         (dirs (emrs-dirdiff-test--fixture root))
         (buffer (emrs-dirdiff--open (car dirs) (cdr dirs))))
    (unwind-protect
        (with-current-buffer buffer
          (should (eq emrs-dirdiff--state 'running))
          (let ((err (should-error (emrs-dirdiff-rescan '(4)) :type 'user-error)))
            (should (string-match-p "C-c C-k" (cadr err))))
          (emrs-dirdiff--rescan-paths '("deep"))
          (should (equal emrs-dirdiff--rescan-queue '("deep")))
          (emrs-dirdiff-stop)
          (should (eq emrs-dirdiff--state 'stopped))
          (should-not emrs-dirdiff--rescan-queue)
          (should-not emrs-dirdiff--stream)
          ;; A stream cancelled otherwise does not start queued rescans either.
          (emrs-dirdiff-rescan)
          (setq emrs-dirdiff--rescan-queue (list "deep"))
          (emrs-cancel emrs-dirdiff--stream)
          (should (eq emrs-dirdiff--state 'stopped))
          (should-not emrs-dirdiff--rescan-queue)
          (should-not emrs-dirdiff--stream))
      (when (buffer-live-p buffer) (kill-buffer buffer))
      (delete-directory root t))))

(ert-deftest emrs-dirdiff-test-rescan-after-stop-stays-incomplete ()
  "After a stopped comparison a finished rescan of one entry does not make
the header claim a complete result; only `g' does."
  (let* ((root (make-temp-file "emrs-dirdiff-inc" t))
         (dirs (emrs-dirdiff-test--fixture root))
         (buffer (emrs-dirdiff--open (car dirs) (cdr dirs))))
    (unwind-protect
        (with-current-buffer buffer
          (emrs-dirdiff-stop)
          (should (eq emrs-dirdiff--state 'stopped))
          (puthash "only-a.txt" t emrs-dirdiff--marks)
          (emrs-dirdiff--rescan-paths '("same.txt"))
          (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
          (should (equal (emrs-dirdiff-test--header buffer)
                         "Incomplete · 0 differences so far   g to compare again"))
          (should (string-suffix-p " · incomplete" mode-line-process))
          ;; What was not reached is not gone.
          (should (gethash "only-a.txt" emrs-dirdiff--marks))
          (emrs-dirdiff--rescan-paths '("changed.txt"))
          (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
          (should (equal (emrs-dirdiff-test--header buffer)
                         "Incomplete · 1 difference so far · 1 changed   g to compare again"))
          (emrs-dirdiff-rescan)
          (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
          (should (equal (emrs-dirdiff-test--header buffer)
                         "2 changed · 1 only in A · 1 only in B · 1 kind differs · 3 same (hidden)"))
          (should-not (string-match-p "incomplete" mode-line-process)))
      (when (buffer-live-p buffer) (kill-buffer buffer))
      (delete-directory root t))))

(ert-deftest emrs-dirdiff-test-stopped-rescan-keeps-results ()
  "A stopped or failed rescan keeps the results it was to replace."
  (emrs-dirdiff-test--with-fixture (_root _a b buffer)
    (emrs-dirdiff-test--put b "deep/er/n.txt" "1\n")
    (with-current-buffer buffer
      (cl-flet ((check-kept ()
                  (should (equal (emrs-dirdiff-test--body buffer) emrs-dirdiff-test--tree))
                  (should (eql (gethash "" emrs-dirdiff--done) 3))
                  (should (eql (gethash "deep" emrs-dirdiff--done) 1))
                  (should (eql (gethash "deep/er" emrs-dirdiff--done) 1))
                  (should-not emrs-dirdiff--rescan)))
        ;; Stopped before anything arrived; the queue behind it is dropped.
        (emrs-dirdiff--rescan-paths '("deep" "only-a.txt"))
        (emrs-dirdiff-stop)
        (should (eq emrs-dirdiff--state 'stopped))
        (check-kept)
        ;; Failed after its results arrived, so they are taken back.
        (emrs-dirdiff-test--goto "deep")
        (emrs-dirdiff-rescan '(4))
        (dolist (item '((:path "deep/er" :kind "dir" :status "done" :same 2)
                        (:path "deep/new" :kind "file" :status "only-a" :a (:size 1 :mtime 1.0))
                        (:path "deep" :kind "dir" :status "done" :same 2)))
          (emrs-dirdiff--model-add item))
        (should (eql (gethash "" emrs-dirdiff--done) 4))
        (emrs-dirdiff--cancel-stream)
        (emrs-dirdiff--on-end 'failed '(:message "boom"))
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'failed))
        (check-kept)
        ;; Another rescan that finishes does not hide that.
        (emrs-dirdiff--rescan-paths '("changed.txt"))
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
        (should (string-prefix-p "Incomplete (deep, only-a.txt) · 5 differences so far · "
                                 (emrs-dirdiff-test--header buffer)))
        ;; Both paths compared to the end: complete again.
        (emrs-dirdiff--rescan-paths '("deep" "only-a.txt"))
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
        (should (equal (emrs-dirdiff-test--header buffer)
                       "1 changed · 1 only in A · 1 only in B · 1 kind differs · 4 same (hidden)"))))))

(ert-deftest emrs-dirdiff-test-replaced-rescan-keeps-results ()
  "A rescan cut short by a new one, or never started, keeps the results."
  (emrs-dirdiff-test--with-fixture (_root _a _b buffer)
    (with-current-buffer buffer
      (cl-flet ((check-kept ()
                  (should (equal (emrs-dirdiff-test--body buffer) emrs-dirdiff-test--tree))
                  (should (eql (gethash "" emrs-dirdiff--done) 3))
                  (should (eql (gethash "deep/er" emrs-dirdiff--done) 1))))
        (check-kept)
        ;; The second starts while the first is running.
        (emrs-dirdiff--compare "deep")
        (emrs-dirdiff--compare "changed.txt")
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
        (check-kept)
        ;; The module does not take the request.
        (cl-letf (((symbol-function 'emrs-call-stream)
                   (lambda (&rest _) (signal 'emrs-error '(service "refused" nil)))))
          (emrs-dirdiff--compare "deep"))
        (should (eq emrs-dirdiff--state 'failed))
        (check-kept)))))

(ert-deftest emrs-dirdiff-test-stopped-rescan-keeps-identical ()
  "A stopped rescan keeps the identical entries, in the module too."
  (emrs-dirdiff-test--with-trees (_root a b buffer)
      (dotimes (i 50)
        (dolist (dir (list a b))
          (emrs-dirdiff-test--put dir (format "d/s%d" i) "same")))
    (with-current-buffer buffer
      (cl-flet ((same-paths ()
                  (should (emrs-dirdiff-test--wait
                           (lambda () (eq (car (gethash "d" emrs-dirdiff--same)) 'done))))
                  (cl-count-if (lambda (path) (string-prefix-p "d/s" path))
                               (emrs-dirdiff-test--paths buffer))))
        ;; Before the entries were ever fetched, so they are asked for after it.
        (emrs-dirdiff--compare "d")
        (emrs-dirdiff-stop)
        (should (eq emrs-dirdiff--state 'stopped))
        (emrs-dirdiff-toggle-same)
        (puthash "d" 'open emrs-dirdiff--folds)
        (emrs-dirdiff--redraw)
        (should (eql (gethash "d" emrs-dirdiff--done) 50))
        (should (= (same-paths) 50))
        ;; One identical file.
        (emrs-dirdiff--rescan-paths '("d/s2"))
        (emrs-dirdiff-stop)
        (emrs-dirdiff--redraw)
        (should (eql (gethash "d" emrs-dirdiff--done) 50))
        (should (= (same-paths) 50))
        (should (member "d/s2" (emrs-dirdiff-test--paths buffer)))))))

(ert-deftest emrs-dirdiff-test-hidden-buffer-not-redrawn ()
  "A buffer no window shows is not redrawn; showing it redraws it."
  (let* ((root (make-temp-file "emrs-dirdiff-hide" t))
         (dirs (emrs-dirdiff-test--fixture root))
         (buffer (emrs-dirdiff--open (car dirs) (cdr dirs))))
    (unwind-protect
        (with-current-buffer buffer
          (should-not (get-buffer-window buffer t))
          (should (emrs-dirdiff-test--wait
                   (lambda () (and (eq emrs-dirdiff--state 'done)
                                   (not emrs-dirdiff--redraw-timer)))))
          (should emrs-dirdiff--dirty)
          (should (string-prefix-p "Comparing…" (emrs-dirdiff-test--header buffer)))
          (should (memq #'emrs-dirdiff--on-shown window-buffer-change-functions))
          (save-window-excursion
            (set-window-buffer (selected-window) buffer)
            (emrs-dirdiff--on-shown (selected-window)))
          (should-not emrs-dirdiff--dirty)
          (should (equal (emrs-dirdiff-test--header buffer)
                         "2 changed · 1 only in A · 1 only in B · 1 kind differs · 3 same (hidden)")))
      (when (buffer-live-p buffer) (kill-buffer buffer))
      (delete-directory root t))))

(ert-deftest emrs-dirdiff-test-unreadable-root ()
  "A root that cannot be read shows as an error in the header."
  (skip-unless (not (zerop (user-uid))))
  (let* ((root (make-temp-file "emrs-dirdiff-unr" t))
         (dirs (emrs-dirdiff-test--fixture root))
         (buffer nil))
    (unwind-protect
        (progn
          (set-file-modes (car dirs) #o000)
          (setq buffer (emrs-dirdiff--open (car dirs) (cdr dirs)))
          (emrs-dirdiff-test--wait-done buffer)
          (let ((header (emrs-dirdiff-test--header buffer)))
            (should (string-prefix-p "Error: " header))
            (should-not (string-match-p "No differences" header))))
      (set-file-modes (car dirs) #o755)
      (when (buffer-live-p buffer) (kill-buffer buffer))
      (delete-directory root t))))

;;;; Module

(defconst emrs-dirdiff-test--file (or load-file-name buffer-file-name)
  "The file of these tests, from which the repository root is found.")

;;;; A root that is another directory than at the opening

(defun emrs-dirdiff-test--whole-header (buffer)
  "All header lines of BUFFER."
  (with-current-buffer buffer
    (emrs-dirdiff--redraw)
    (save-excursion
      (goto-char (point-min))
      (search-forward "\n\n")
      (buffer-substring-no-properties (point-min) (match-beginning 0)))))

(defun emrs-dirdiff-test--replace (root dir)
  "Put an empty directory in the place of DIR, which is moved aside in ROOT.
The old one still exists, so the new one has another identity."
  (rename-file dir (concat root "/aside"))
  (make-directory dir))

(defun emrs-dirdiff-test--put-back (root dir)
  "Undo `emrs-dirdiff-test--replace' of DIR."
  (delete-directory dir t)
  (rename-file (concat root "/aside") dir))

(defun emrs-dirdiff-test--compare-again (buffer &optional command)
  "Run COMMAND (default g) in BUFFER and wait until it is done."
  (with-current-buffer buffer
    (funcall (or command #'emrs-dirdiff-rescan)))
  (should (eq (emrs-dirdiff-test--wait-done buffer) 'done)))

(defconst emrs-dirdiff-test--other-b
  (concat "B is another directory than when this comparison was opened"
          " (disk unmounted?)"))

(ert-deftest emrs-dirdiff-test-other-root-header ()
  "The header warns while the last full comparison found another root."
  (emrs-dirdiff-test--with-fixture (root _a b buffer)
    (emrs-dirdiff-test--replace root b)
    (emrs-dirdiff-test--compare-again buffer)
    (should (string-search (concat "\n" emrs-dirdiff-test--other-b)
                           (emrs-dirdiff-test--whole-header buffer)))
    (with-current-buffer buffer
      (goto-char (point-min))
      (search-forward emrs-dirdiff-test--other-b)
      (should (eq (get-text-property (match-beginning 0) 'face) 'warning)))
    ;; An option toggle compares again and keeps what was remembered.
    (emrs-dirdiff-test--compare-again buffer #'emrs-dirdiff-toggle-whitespace)
    (should (string-search emrs-dirdiff-test--other-b
                           (emrs-dirdiff-test--whole-header buffer)))
    (emrs-dirdiff-test--put-back root b)
    (emrs-dirdiff-test--compare-again buffer)
    (should-not (string-search "another directory"
                               (emrs-dirdiff-test--whole-header buffer)))))

(ert-deftest emrs-dirdiff-test-other-root-both ()
  "One warning names both roots when both are other directories."
  (emrs-dirdiff-test--with-fixture (root a b buffer)
    (emrs-dirdiff-test--replace root b)
    (rename-file a (concat root "/aside-a"))
    (make-directory a)
    (emrs-dirdiff-test--compare-again buffer)
    (should (string-search
             (concat "A and B are other directories than when this comparison"
                     " was opened (disk unmounted?)")
             (emrs-dirdiff-test--whole-header buffer)))))

(ert-deftest emrs-dirdiff-test-other-root-questions ()
  "Every copy and delete question starts with the warning; both still run."
  (emrs-dirdiff-test--with-fixture (root a b buffer)
    (emrs-dirdiff-test--replace root b)
    (emrs-dirdiff-test--compare-again buffer)
    (with-current-buffer buffer
      (let ((warned (concat "Warning: " emrs-dirdiff-test--other-b "\n")))
        ;; More marked entries than the question lists.
        (dotimes (i 12)
          (emrs-dirdiff-test--put a (format "many%02d" i) "x"))
        (emrs-dirdiff-test--compare-again buffer)
        (dotimes (i 12)
          (puthash (format "many%02d" i) t emrs-dirdiff--marks))
        (dolist (command (list #'emrs-dirdiff-copy-a-to-b #'emrs-dirdiff-delete))
          (emrs-dirdiff-test--answering nil ?a
            (funcall command)
            (should (string-prefix-p warned (car emrs-dirdiff-test--prompts)))))
        (clrhash emrs-dirdiff--marks)
        (emrs-dirdiff-test--goto "only-a.txt")
        (emrs-dirdiff-test--answering t nil
          (emrs-dirdiff-copy-a-to-b)
          (should (string-prefix-p warned (car emrs-dirdiff-test--prompts))))
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
        (should (file-exists-p (concat b "/only-a.txt")))
        (emrs-dirdiff-test--goto "changed.txt")
        (emrs-dirdiff-test--answering t nil
          (emrs-dirdiff-delete)
          (should (string-prefix-p warned (car emrs-dirdiff-test--prompts))))
        (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
        (should-not (file-exists-p (concat a "/changed.txt")))))))

(ert-deftest emrs-dirdiff-test-other-root-swap ()
  "After x the warning names the side the other directory is on now."
  (emrs-dirdiff-test--with-fixture (root _a b buffer)
    (emrs-dirdiff-test--replace root b)
    (emrs-dirdiff-test--compare-again buffer)
    (emrs-dirdiff-test--compare-again buffer #'emrs-dirdiff-swap)
    (let ((header (emrs-dirdiff-test--whole-header buffer)))
      (should (string-search "\nA is another directory than when" header))
      (should-not (string-search "B is another" header)))
    (emrs-dirdiff-test--put-back root b)
    (emrs-dirdiff-test--compare-again buffer)
    (should-not (string-search "another directory"
                               (emrs-dirdiff-test--whole-header buffer)))))

(ert-deftest emrs-dirdiff-test-other-root-reopened ()
  "Opening the pair again remembers the roots anew."
  (emrs-dirdiff-test--with-fixture (root a b buffer)
    (emrs-dirdiff-test--replace root b)
    (emrs-dirdiff-test--compare-again buffer)
    (should (string-search "another directory"
                           (emrs-dirdiff-test--whole-header buffer)))
    (should (eq (emrs-dirdiff--open a b) buffer))
    (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
    (should-not (string-search "another directory"
                               (emrs-dirdiff-test--whole-header buffer)))
    ;; The new directory is the remembered one now.
    (emrs-dirdiff-test--put-back root b)
    (emrs-dirdiff-test--compare-again buffer)
    (should (string-search emrs-dirdiff-test--other-b
                           (emrs-dirdiff-test--whole-header buffer)))))

(ert-deftest emrs-dirdiff-test-other-root-ordinary ()
  "No warning for the same roots, a swap or a root that is missing."
  (emrs-dirdiff-test--with-fixture (root _a b buffer)
    (let ((quiet (lambda ()
                   (should-not (string-search
                                "another directory"
                                (emrs-dirdiff-test--whole-header buffer)))
                   (with-current-buffer buffer
                     (emrs-dirdiff-test--goto "changed.txt")
                     (emrs-dirdiff-test--answering nil ?a
                       (emrs-dirdiff-delete)
                       (should (string-prefix-p
                                "Delete " (car emrs-dirdiff-test--prompts))))))))
      (emrs-dirdiff-test--compare-again buffer)
      (funcall quiet)
      (emrs-dirdiff-test--compare-again buffer #'emrs-dirdiff-swap)
      (funcall quiet)
      (rename-file b (concat root "/aside"))
      (with-current-buffer buffer
        (emrs-dirdiff-rescan))
      (emrs-dirdiff-test--wait-done buffer)
      (should-not (string-search "another directory"
                                 (emrs-dirdiff-test--whole-header buffer)))
      (rename-file (concat root "/aside") b)
      (emrs-dirdiff-test--compare-again buffer)
      (funcall quiet))))

(ert-deftest emrs-dirdiff-test-other-root-none-at-open ()
  "A root without an identity at the opening gets the first one found."
  (let* ((root (make-temp-file "emrs-dirdiff-fx" t))
         (dirs (emrs-dirdiff-test--fixture root))
         (buffer nil))
    (unwind-protect
        (progn
          ;; As if B could not be read just then.
          (cl-letf* ((real (symbol-function 'emrs-dirdiff--root-id))
                     ((symbol-function 'emrs-dirdiff--root-id)
                      (lambda (side) (and (eq side 'a) (funcall real side)))))
            (setq buffer (emrs-dirdiff--open (car dirs) (cdr dirs))))
          (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
          (emrs-dirdiff-test--compare-again buffer)
          (should-not (string-search "another directory"
                                     (emrs-dirdiff-test--whole-header buffer)))
          (emrs-dirdiff-test--replace root (cdr dirs))
          (emrs-dirdiff-test--compare-again buffer)
          (should (string-search emrs-dirdiff-test--other-b
                                 (emrs-dirdiff-test--whole-header buffer))))
      (when (buffer-live-p buffer) (kill-buffer buffer))
      (delete-directory root t))))

(defun emrs-dirdiff-test--root ()
  "Return the repository root, the directory above tests/ holding Cargo.toml."
  (file-name-as-directory
   (file-truename (locate-dominating-file emrs-dirdiff-test--file "Cargo.toml"))))

(ert-deftest emrs-dirdiff-test-module-versions-agree ()
  "Cargo.toml, the Version header, the constant and the loaded module agree."
  (let* ((root (emrs-dirdiff-test--root))
         (cargo (with-temp-buffer
                  (insert-file-contents (expand-file-name "Cargo.toml" root))
                  (goto-char (point-min))
                  (re-search-forward "^version *= *\"\\([^\"]+\\)\"")
                  (match-string 1)))
         (header (with-temp-buffer
                   (insert-file-contents (expand-file-name "lisp/emrs-dirdiff.el" root))
                   (lm-version)))
         (loaded (progn (emrs-dirdiff--load-module)
                        (plist-get (emrs-module-info 'emrs-dirdiff) :version))))
    (should (equal cargo header))
    (should (equal cargo emrs-dirdiff-module-version))
    (should (equal cargo loaded))))

(ert-deftest emrs-dirdiff-test-module-registration ()
  "The module is registered with the constant's version, the release URL and this checkout."
  (let ((entry (gethash 'emrs-dirdiff emrs-install--registry)))
    (should (equal (plist-get entry :version) emrs-dirdiff-module-version))
    (should (equal (plist-get entry :url)
                   "https://github.com/tohammer/emrs-dirdiff/releases/download"))
    (should (equal (file-name-as-directory
                    (file-truename (emrs-install--checkout 'emrs-dirdiff)))
                   (emrs-dirdiff-test--root)))))

;;;; The menu

(defconst emrs-dirdiff-test--spec-keys
  '("RET" "e" "o" "O" "d" "n" "p" "N" "P" "TAB" "^" "s" "i" "/" "f" "m" "u" "U"
    ">" "<" "D" "w" "c" "t" "W" "v" "x" "g" "C-c C-k" "q")
  "The keys of the spec's table other than ?, which opens the menu.")

(defun emrs-dirdiff-test--menu-keys ()
  "The keys of the suffixes in the layout of `emrs-dirdiff-menu'."
  (let (keys)
    (named-let walk ((x (get 'emrs-dirdiff-menu 'transient--layout)))
      (cond ((vectorp x) (walk (append x nil)))
            ((consp x)
             ;; A suffix is (CLASS . PLIST) in newer transient versions and
             ;; (LEVEL CLASS PLIST) in older ones (Emacs 30.1's), where
             ;; the walk reaches PLIST itself.
             (let ((plist (cond ((keywordp (car x)) x)
                                ((symbolp (car x)) (cdr x)))))
               (when (and (proper-list-p plist) (stringp (plist-get plist :key)))
                 (push (plist-get plist :key) keys)))
             (when (proper-list-p x)
               (dolist (y x)
                 (when (or (consp y) (vectorp y)) (walk y)))))))
    keys))

(ert-deftest emrs-dirdiff-test-menu ()
  "The menu is a transient prefix with every key and the current settings."
  (require 'emrs-dirdiff-menu)
  (should (commandp 'emrs-dirdiff-menu))
  (should (get 'emrs-dirdiff-menu 'transient--prefix))
  (should (eq (lookup-key emrs-dirdiff-mode-map "?") 'emrs-dirdiff-menu))
  (let ((keys (emrs-dirdiff-test--menu-keys)))
    (dolist (key emrs-dirdiff-test--spec-keys)
      (should (member key keys)))
    (should (= (length keys) (length (delete-dups (copy-sequence keys))))))
  ;; Every suffix runs a command the mode binds to the same key.
  (let ((checked 0))
    (dolist (key emrs-dirdiff-test--spec-keys)
      (let ((suffix (transient-get-suffix 'emrs-dirdiff-menu key)))
        (should suffix)
        (let ((command (plist-get (if (integerp (car suffix)) (nth 2 suffix) (cdr suffix))
                                  :command)))
          (unless (equal key "q")
            (should (eq (lookup-key emrs-dirdiff-mode-map (kbd key)) command)))
          (cl-incf checked))))
    (should (= checked (length emrs-dirdiff-test--spec-keys)))))

(ert-deftest emrs-dirdiff-test-menu-descriptions ()
  "Toggles show the settings of the buffer, and follow them."
  (require 'emrs-dirdiff-menu)
  (emrs-dirdiff-test--with-fixture (_root _a _b buffer)
    (with-current-buffer buffer
      (should (equal (emrs-dirdiff-menu--same) "identical entries [hidden]"))
      (should (equal (emrs-dirdiff-menu--ignore-files) "ignore files [on]"))
      (should (equal (emrs-dirdiff-menu--whitespace) "ignore whitespace [off]"))
      (should (equal (emrs-dirdiff-menu--by 'content "content") "compare by content [on]"))
      (should (equal (emrs-dirdiff-menu--by 'size-time "size and time")
                     "compare by size and time [off]"))
      (should (equal (emrs-dirdiff-menu--view) "view: tree"))
      (should (equal (emrs-dirdiff-menu--filter-status) "status filter [all]"))
      (should (equal (emrs-dirdiff-menu--marks) "Act on the entry at point"))
      (emrs-dirdiff-toggle-same)
      (should (equal (emrs-dirdiff-menu--same) "identical entries [shown]"))
      (emrs-dirdiff-toggle-view)
      (emrs-dirdiff-cycle-status-filter)
      (puthash "changed.txt" t emrs-dirdiff--marks)
      (should (equal (emrs-dirdiff-menu--view) "view: sections"))
      (should (equal (emrs-dirdiff-menu--filter-status) "status filter [changed]"))
      (should (equal (emrs-dirdiff-menu--marks) "Act on the 1 marked entry"))
      (emrs-dirdiff-toggle-whitespace)
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should (equal (emrs-dirdiff-menu--whitespace) "ignore whitespace [on]"))
      (emrs-dirdiff-compare-size-time)
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should (equal (emrs-dirdiff-menu--by 'size-time "size and time")
                     "compare by size and time [on]"))
      (emrs-dirdiff-toggle-ignore-files)
      (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
      (should (equal (emrs-dirdiff-menu--ignore-files) "ignore files [off]"))
      ;; From another buffer the menu reads the buffer it was opened from.
      (with-temp-buffer
        (let ((transient--original-buffer buffer))
          (should (equal (emrs-dirdiff-menu--ignore-files) "ignore files [off]")))))))

;;;; A copy over a file keeps its `user.' attributes (ADR 0005)

;; Python sets and reads them: Emacs cannot, and setfattr is often missing.

(defun emrs-dirdiff-test--python (code &rest args)
  "Run the Python CODE with ARGS; return (STATUS . OUTPUT)."
  (with-temp-buffer
    (let ((status (apply #'call-process "python3" nil t nil "-I" "-c" code args)))
      (cons status (buffer-string)))))

(defun emrs-dirdiff-test--need-attributes ()
  "Skip unless `user.' attributes can be set and read here."
  (unless (eq system-type 'gnu/linux)
    (ert-skip "Attributes are kept on Linux only"))
  (unless (executable-find "python3")
    (ert-skip "No python3 to set extended attributes"))
  (let ((file (make-temp-file "emrs-dirdiff-xattr")))
    (unwind-protect
        (pcase-let ((`(,status . ,output)
                     (emrs-dirdiff-test--python
                      "import os, sys; os.setxattr(sys.argv[1], 'user.probe', b'1')" file)))
          (unless (eql status 0)
            (ert-skip (format "No user.* attributes in %s: %s"
                              temporary-file-directory output))))
      (delete-file file))))

(defun emrs-dirdiff-test--set-attribute (file name value)
  "Set the extended attribute NAME of FILE to VALUE."
  (should (equal (emrs-dirdiff-test--python
                  "import os, sys; os.setxattr(sys.argv[1], sys.argv[2], sys.argv[3].encode())"
                  file name value)
                 '(0 . ""))))

(defun emrs-dirdiff-test--attributes (file)
  "Return the `user.' attributes of FILE as sorted lines \"NAME=VALUE\"."
  (pcase-let ((`(,status . ,output)
               (emrs-dirdiff-test--python "\
import os, sys
for n in sorted(os.listxattr(sys.argv[1])):
    if n.startswith('user.'): print(n + '=' + os.getxattr(sys.argv[1], n).decode())"
                                          file)))
    (should (eql status 0))
    (split-string output "\n" t)))

(defun emrs-dirdiff-test--mtime (file)
  "The modification time of FILE."
  (file-attribute-modification-time (file-attributes file)))

(defmacro emrs-dirdiff-test--with-pair (vars setup &rest body)
  "As `emrs-dirdiff-test--with-trees', with a changed file \"f\" in VARS.
SETUP runs once the file is there on both sides; BODY runs in the buffer
with point on it and the question answered yes."
  (declare (indent 2))
  (pcase-let ((`(,_ ,a ,b ,buffer) vars))
    `(progn
       (emrs-dirdiff-test--need-attributes)
       (emrs-dirdiff-test--with-trees ,vars
           (progn (emrs-dirdiff-test--put ,a "f" "new\n")
                  (emrs-dirdiff-test--put ,b "f" "old, longer\n")
                  ,setup)
         (with-current-buffer ,buffer
           (emrs-dirdiff-test--goto "f")
           (emrs-dirdiff-test--answering t nil
             ,@body))))))

(defun emrs-dirdiff-test--copied-reporting (b regexp)
  "Copy A → B and check the report, whose reason matches REGEXP.
B is the root of side B, where \"f\" must have the new contents."
  (emrs-dirdiff-copy-a-to-b)
  (should-not emrs-dirdiff-test--warnings)
  (should (string-match-p
           (concat "\\`Copy A → B: 1 of 1 done; extended attributes not kept, f (.*"
                   regexp ".*)\\'")
           (car emrs-dirdiff-test--messages)))
  (should (equal (emrs-dirdiff-test--read (concat b "/f")) "new\n"))
  (should (equal (emrs-dirdiff-test--names b) '("f"))))

(ert-deftest emrs-dirdiff-test-copy-keeps-attributes ()
  "An overwritten file keeps its `user.' attributes and gets none of the source's."
  (emrs-dirdiff-test--with-pair (_root a b buffer)
      (progn (emrs-dirdiff-test--set-attribute (concat b "/f") "user.kept" "of the target")
             (emrs-dirdiff-test--set-attribute (concat b "/f") "user.both" "target")
             (emrs-dirdiff-test--set-attribute (concat a "/f") "user.both" "source")
             (emrs-dirdiff-test--set-attribute (concat a "/f") "user.source" "x")
             (set-file-modes (concat a "/f") #o640))
    (princ (format "user.* attributes tested in %s\n" temporary-file-directory))
    (let ((time (emrs-dirdiff-test--mtime (concat a "/f"))))
      (emrs-dirdiff-copy-a-to-b)
      (should (equal (car emrs-dirdiff-test--messages) "Copy A → B: 1 of 1 done"))
      (should (equal (emrs-dirdiff-test--attributes (concat b "/f"))
                     '("user.both=target" "user.kept=of the target")))
      (should (equal (emrs-dirdiff-test--read (concat b "/f")) "new\n"))
      (should (= (file-modes (concat b "/f")) #o640))
      (should (equal (emrs-dirdiff-test--mtime (concat b "/f")) time))
      (should (equal (emrs-dirdiff-test--names b) '("f"))))))

(ert-deftest emrs-dirdiff-test-copy-keeps-attributes-read-only-source ()
  "The attributes are kept when the copy is read-only, and so is its mode."
  (emrs-dirdiff-test--with-pair (_root a b buffer)
      (progn (emrs-dirdiff-test--set-attribute (concat b "/f") "user.kept" "1")
             (set-file-modes (concat a "/f") #o444))
    (let ((time (emrs-dirdiff-test--mtime (concat a "/f"))))
      (emrs-dirdiff-copy-a-to-b)
      (should (equal (car emrs-dirdiff-test--messages) "Copy A → B: 1 of 1 done"))
      (should (equal (emrs-dirdiff-test--attributes (concat b "/f")) '("user.kept=1")))
      (should (= (file-modes (concat b "/f")) #o444))
      (should (equal (emrs-dirdiff-test--mtime (concat b "/f")) time)))))

(ert-deftest emrs-dirdiff-test-copy-without-attributes-is-quiet ()
  "No message without attributes, and no module call for a new file."
  (emrs-dirdiff-test--with-pair (_root a b buffer)
      (emrs-dirdiff-test--put a "g" "g\n")
    (puthash "f" t emrs-dirdiff--marks)
    (puthash "g" t emrs-dirdiff--marks)
    (let ((call (symbol-function 'emrs-call-sync))
          (requests nil))
      (cl-letf (((symbol-function 'emrs-call-sync)
                 (lambda (instance request &rest args)
                   (push (car request) requests)
                   (apply call instance request args))))
        (emrs-dirdiff-copy-a-to-b))
      (should (equal requests '(:keep-attributes))))
    (should (equal (car emrs-dirdiff-test--messages) "Copy A → B: 2 of 2 done"))))

(ert-deftest emrs-dirdiff-test-copy-reports-unreadable-attributes ()
  "Attributes of an unreadable target are reported; the copy goes through."
  (skip-unless (not (zerop (user-uid))))
  (emrs-dirdiff-test--with-pair (_root _a b buffer)
      (emrs-dirdiff-test--set-attribute (concat b "/f") "user.kept" "1")
    ;; After the comparison, which has to read it.
    (set-file-modes (concat b "/f") #o200)
    (emrs-dirdiff-test--copied-reporting b "user\\.kept: Permission denied")))

(ert-deftest emrs-dirdiff-test-copy-reports-failing-module ()
  "A module that does not answer, or is older, does not stop the copy."
  (dolist (case (list (cons (lambda (_call _instance _request &rest _)
                              (signal 'emrs-error
                                      '(timeout "No reply within the timeout" nil)))
                            "No reply within the timeout")
                      ;; As a module that does not know the request answers.
                      (cons (lambda (call instance request &rest args)
                              (apply call instance (cons :no-such-request (cdr request)) args))
                            "the module is older than this package; rebuild it")))
    (emrs-dirdiff-test--with-pair (_root _a b buffer)
        (emrs-dirdiff-test--set-attribute (concat b "/f") "user.kept" "1")
      (let ((call (symbol-function 'emrs-call-sync)))
        (cl-letf (((symbol-function 'emrs-call-sync)
                   (lambda (&rest args) (apply (car case) call args))))
          (emrs-dirdiff-test--copied-reporting b (concat "\\(?:" (cdr case) "\\)")))))))

(defmacro emrs-dirdiff-test--copying-five (calls answer &rest body)
  "Copy five changed files with `emrs-call-sync' replaced by ANSWER.
ANSWER is called with the real function, the number of the call and the
arguments.  CALLS counts the calls.  BODY runs after the copy."
  (declare (indent 2))
  `(progn
     (skip-unless (eq system-type 'gnu/linux))
     (emrs-dirdiff-test--with-trees (_root a b buffer)
         (dolist (name '("f1" "f2" "f3" "f4" "f5"))
           (emrs-dirdiff-test--put a name "new\n")
           (emrs-dirdiff-test--put b name "old, longer\n"))
       (with-current-buffer buffer
         (let ((call (symbol-function 'emrs-call-sync))
               (,calls 0))
           (cl-letf (((symbol-function 'emrs-call-sync)
                      (lambda (&rest args)
                        (apply ,answer call (cl-incf ,calls) args))))
             (dolist (name '("f1" "f2" "f3" "f4" "f5"))
               (puthash name t emrs-dirdiff--marks))
             (emrs-dirdiff-test--answering t nil
               (emrs-dirdiff-copy-a-to-b)
               ,@body)))))))

(defun emrs-dirdiff-test--fail (message)
  "Signal the error of a module that answers with MESSAGE."
  (signal 'emrs-error (list 'service message nil)))

(ert-deftest emrs-dirdiff-test-copy-groups-attribute-failures ()
  "Files are counted by reason, and only the first of them named."
  (emrs-dirdiff-test--copying-five calls
      (lambda (_call n &rest _)
        (emrs-dirdiff-test--fail (if (= n 2) "other" "boom")))
    (should (= calls 5))
    (should (equal (car emrs-dirdiff-test--messages)
                   (concat "Copy A → B: 5 of 5 done"
                           "; extended attributes not kept for 4 files: f1, f3, f4, … (boom)"
                           "; extended attributes not kept, f2 (other)")))))

(ert-deftest emrs-dirdiff-test-copy-shortens-long-reasons ()
  "A long reason is cut."
  (emrs-dirdiff-test--copying-five calls
      (lambda (&rest _) (emrs-dirdiff-test--fail (make-string 500 ?x)))
    (should (equal (car emrs-dirdiff-test--messages)
                   (concat "Copy A → B: 5 of 5 done"
                           "; extended attributes not kept for 5 files: f1, f2, f3, … ("
                           (make-string 99 ?x) "…)")))))

(ert-deftest emrs-dirdiff-test-copy-asks-a-silent-module-once ()
  "After a timeout the module is not asked again during the action."
  (emrs-dirdiff-test--copying-five calls
      (lambda (&rest _)
        (signal 'emrs-error '(timeout "No reply within the timeout" nil)))
    (should (= calls 1))
    (should (equal (car emrs-dirdiff-test--messages)
                   (concat "Copy A → B: 5 of 5 done"
                           "; extended attributes not kept for 5 files: f1, f2, f3, … "
                           "(No reply within the timeout)")))
    ;; The next action asks again.
    (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
    (emrs-dirdiff-test--put a "f1" "newer, much longer\n")
    (emrs-dirdiff-rescan)
    (should (eq (emrs-dirdiff-test--wait-done buffer) 'done))
    (emrs-dirdiff-test--goto "f1")
    (emrs-dirdiff-copy-a-to-b)
    (should (= calls 2))))

(ert-deftest emrs-dirdiff-test-copy-asks-an-old-module-once ()
  "A module that does not know the request is asked once per action."
  (emrs-dirdiff-test--copying-five calls
      (lambda (call _n instance request &rest args)
        (apply call instance (cons :no-such-request (cdr request)) args))
    (should (= calls 1))
    (should (equal (car emrs-dirdiff-test--messages)
                   (concat "Copy A → B: 5 of 5 done"
                           "; extended attributes not kept for 5 files: f1, f2, f3, … "
                           "(the module is older than this package; rebuild it)")))))

(ert-deftest emrs-dirdiff-test-copy-restores-mode-after-failed-call ()
  "A call that ends while the module has the copy writable leaves no such mode."
  (emrs-dirdiff-test--with-pair (_root a b buffer)
      (set-file-modes (concat a "/f") #o444)
    (cl-letf (((symbol-function 'emrs-call-sync)
               (lambda (_instance request &rest _)
                 (set-file-modes (decode-coding-string (plist-get (cdr request) :to) 'utf-8)
                                 #o600)
                 (signal 'emrs-error '(timeout "No reply within the timeout" nil)))))
      (emrs-dirdiff-test--copied-reporting b "No reply"))
    (should (= (file-modes (concat b "/f")) #o444))))

(ert-deftest emrs-dirdiff-test-copy-quit-while-keeping-attributes ()
  "C-g while the attributes are set leaves the target, and no unfinished copy."
  (emrs-dirdiff-test--with-pair (_root _a b buffer)
      (emrs-dirdiff-test--set-attribute (concat b "/f") "user.kept" "1")
    (let ((quitted nil))
      (cl-letf (((symbol-function 'emrs-call-sync)
                 (lambda (&rest _) (signal 'quit nil))))
        (condition-case nil
            (emrs-dirdiff-copy-a-to-b)
          (quit (setq quitted t))))
      (should quitted)
      (should (member "Copy A → B interrupted: 0 of 1 done" emrs-dirdiff-test--messages)))
    (should (equal (emrs-dirdiff-test--read (concat b "/f")) "old, longer\n"))
    (should (equal (emrs-dirdiff-test--attributes (concat b "/f")) '("user.kept=1")))
    (should (equal (emrs-dirdiff-test--names b) '("f")))))

(ert-deftest emrs-dirdiff-test-keep-attributes-name-not-utf-8 ()
  "The module gets the file names byte for byte."
  (emrs-dirdiff-test--need-attributes)
  (let ((bad (string-to-multibyte "\xe4\xf6")))
    (emrs-dirdiff-test--with-trees (_root a b buffer)
        (progn (emrs-dirdiff-test--put a (concat "old" bad) "x")
               (emrs-dirdiff-test--put b (concat "new" bad) "x"))
      (emrs-dirdiff-test--set-attribute (concat a "/old" bad) "user.kept" "1")
      (with-current-buffer buffer
        (should-not (emrs-dirdiff--keep-attributes (concat a "/old" bad)
                                                   (concat b "/new" bad))))
      (should (equal (emrs-dirdiff-test--attributes (concat b "/new" bad))
                     '("user.kept=1"))))))

(provide 'emrs-dirdiff-tests)
;;; emrs-dirdiff-tests.el ends here
