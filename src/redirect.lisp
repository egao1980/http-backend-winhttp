(in-package #:http-backend-winhttp)

;;; HTTP redirect helpers (same shape as http-backend-async).

(defun redirect-status-p (status)
  (member status '(301 302 303 307 308) :test #'=))

(defun redirect-preserves-method-p (status)
  (member status '(307 308) :test #'=))

(defun redirect-method (status method)
  "The method a STATUS redirect of METHOD goes out with (RFC 9110 §15.4, as
   the Fetch standard has it, and as http-backend-async does): 303 makes
   anything but HEAD a GET, 301 and 302 make only POST a GET (#21). 307, 308
   and every other case keep METHOD."
  (let ((name (string-upcase (string method))))
    (if (or (and (= status 303) (string/= name "HEAD"))
            (and (member status '(301 302)) (string= name "POST")))
        :get
        method)))

(defun redirect-keeps-body-p (status method)
  "T when a STATUS redirect of METHOD sends the request body again: the
   method stays (REDIRECT-METHOD) and STATUS is not 303. A hop whose method
   became GET drops the body and the headers that describe it."
  (and (/= status 303)
       (eq (redirect-method status method) method)))

(defun resolve-redirect-uri (current-uri location)
  (let* ((loc (if (typep location 'quri:uri)
                  location
                  (quri:uri (string location))))
         (merged (quri:merge-uris loc current-uri)))
    (unless (member (or (quri:uri-scheme merged) "http")
                    '("http" "https") :test #'string-equal)
      (error 'http-redirect-error
             :message (format nil "disallowed redirect scheme ~A"
                              (quri:uri-scheme merged))))
    merged))

(defun %strip-body-headers (headers)
  (remove-if (lambda (pair)
               (member (car pair)
                       '("content-length" "content-type" "content-encoding"
                         "transfer-encoding")
                       :test #'string-equal))
             headers))

(defun prepare-redirect-hop (status uri method body-octets headers cookie-jar
                             accept-encoding-header)
  "Return (values method uri headers body)."
  (let* ((new-method (redirect-method status method))
         (keep-body (redirect-keeps-body-p status method))
         (new-body (if keep-body
                       body-octets
                       (make-array 0 :element-type '(unsigned-byte 8))))
         (headers (copy-list headers)))
    (setf headers (remove "host" headers :key #'car :test #'string-equal)
          headers (remove "cookie" headers :key #'car :test #'string-equal))
    (unless keep-body
      (setf headers (%strip-body-headers headers)))
    (when (and accept-encoding-header
               (not (assoc "accept-encoding" headers :test #'string-equal)))
      (setf headers (acons "accept-encoding" accept-encoding-header headers)))
    (setf headers (inject-cookie-header headers cookie-jar
                                        (quri:render-uri uri)))
    (values new-method uri headers new-body)))
