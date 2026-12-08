(in-package #:http-backend-winhttp/tests)

(deftest winhttp-available-matches-platform
  #+(or win32 windows mswindows)
  (ok (winhttp-available-p))
  #-(or win32 windows mswindows)
  (ok (not (winhttp-available-p))))

(deftest http2-option-constants
  (ok (= 133 http-backend-winhttp::+winhttp-option-enable-http-protocol+))
  (ok (= 134 http-backend-winhttp::+winhttp-option-http-protocol-used+))
  (ok (= 1 http-backend-winhttp::+winhttp-protocol-flag-http2+)))

(deftest maybe-enable-http2-skips-http11
  "Preference :http/1.1 must not call enable (no error on stub)."
  (ok (null (http-backend-winhttp::maybe-enable-http2 nil :http/1.1))))

(deftest maybe-enable-http2-forced-signals-off-windows
  #-(or win32 windows mswindows)
  (ok (signals (http-backend-winhttp::maybe-enable-http2 nil :http/2)
               'http-version-not-available))
  #+(or win32 windows mswindows)
  (ok t))

(deftest negotiated-http-version-enforces
  "Forced :http/2 with stub negotiated 1.1 → http-version-not-available."
  #-(or win32 windows mswindows)
  (progn
    (ok (eq :http/1.1
            (http-backend-winhttp::negotiated-http-version nil :auto)))
    (ok (signals (http-backend-winhttp::negotiated-http-version nil :http/2)
                 'http-version-not-available)))
  #+(or win32 windows mswindows)
  (ok t))

(deftest make-backend-requires-windows
  #+(or win32 windows mswindows)
  (ok (typep (make-winhttp-backend) 'winhttp-backend))
  #-(or win32 windows mswindows)
  (ok (signals (make-winhttp-backend) 'unsupported-operation)))

(deftest body-stream-feed-eof
  "Gray stream used for :want-stream (platform-independent)."
  (let ((s (make-winhttp-body-input-stream :limit 1024)))
    (ok (body-feed s #(1 2 3)))
    (body-eof s)
    (ok (= 1 (read-byte s)))
    (ok (= 2 (read-byte s)))
    (ok (= 3 (read-byte s)))
    (ok (eq :eof (read-byte s nil :eof)))))

(deftest redirect-helpers
  (ok (http-backend-winhttp::redirect-status-p 302))
  (ok (http-backend-winhttp::redirect-preserves-method-p 307))
  (ok (not (http-backend-winhttp::redirect-preserves-method-p 302)))
  (let* ((base (quri:uri "https://a.example/x"))
         (next (http-backend-winhttp::resolve-redirect-uri base "/y")))
    (ok (string-equal "https" (quri:uri-scheme next)))
    (ok (string= "/y" (quri:uri-path next)))))

(deftest-parametrize redirect-hop-method
    ((method status want-method want-body)
     :ids ("head-301" "head-302" "head-303" "head-307" "head-308"
           "post-301" "post-302" "post-303" "post-307" "post-308"
           "put-301" "put-302" "put-303" "put-307" "put-308"
           "delete-301" "delete-302" "delete-303" "delete-307" "delete-308")
     (:head 301 :head t) (:head 302 :head t) (:head 303 :head nil)
     (:head 307 :head t) (:head 308 :head t)
     (:post 301 :get nil) (:post 302 :get nil) (:post 303 :get nil)
     (:post 307 :post t) (:post 308 :post t)
     (:put 301 :put t) (:put 302 :put t) (:put 303 :get nil)
     (:put 307 :put t) (:put 308 :put t)
     (:delete 301 :delete t) (:delete 302 :delete t) (:delete 303 :get nil)
     (:delete 307 :delete t) (:delete 308 :delete t))
  (testing (format nil "#21: ~A answered ~D → ~A, body ~:[dropped~;kept~]"
                   method status want-method want-body)
    (let ((body (babel:string-to-octets "payload")))
      (multiple-value-bind (next-method uri headers next-body)
          (http-backend-winhttp::prepare-redirect-hop
           status (quri:uri "http://example.test/target") method body
           '(("content-type" . "text/plain") ("content-length" . "7")
             ("host" . "example.test"))
           (cl-cookie:make-cookie-jar) nil)
        (declare (ignore uri))
        (ok (eq want-method next-method) (format nil "method ~A" next-method))
        (if want-body
            (progn
              (ok (equalp body next-body) "body sent again")
              (ok (assoc "content-type" headers :test #'string-equal)
                  "Content-Type kept"))
            (progn
              (ok (zerop (length next-body)) "no body")
              (ok (not (assoc "content-type" headers :test #'string-equal))
                  "Content-Type dropped")))))))

(deftest inject-cookie-roundtrip
  (let* ((jar (cl-cookie:make-cookie-jar))
         (url "http://example.com/")
         (_ (cl-cookie:merge-cookies
             jar
             (list (cl-cookie:make-cookie :name "a" :value "1"
                                          :origin-host "example.com"
                                          :path "/" :sanity-check nil))))
         (headers (inject-cookie-header nil jar url)))
    (declare (ignore _))
    (ok (equal "a=1" (cdr (assoc "cookie" headers :test #'string-equal))))))

(deftest wrap-response-stream-identity
  "CE wrap on stream body (want-stream path) is a no-op without Content-Encoding."
  (let* ((src (make-winhttp-body-input-stream :limit 64))
         (ht (make-hash-table :test #'equal)))
    (body-feed src #(9 8 7))
    (body-eof src)
    (multiple-value-bind (out headers)
        (wrap-response-body-stream src ht :decompress t)
      (declare (ignore headers))
      (ok (= 9 (read-byte out)))
      (ok (= 8 (read-byte out)))
      (ok (= 7 (read-byte out))))))

(deftest chunk-frame-roundtrip
  (let* ((data #(1 2 3 4))
         (frame (make-chunk-frame data))
         ;; "4\r\n" + data + "\r\n"
         (prefix (babel:string-to-octets (format nil "4~C~C" #\Return #\Newline)
                                         :encoding :utf-8))
         (suffix (babel:string-to-octets (format nil "~C~C" #\Return #\Newline)
                                         :encoding :utf-8)))
    (ok (= (+ (length prefix) 4 (length suffix)) (length frame)))
    (ok (equalp prefix (subseq frame 0 (length prefix))))
    (ok (equalp data (subseq frame (length prefix) (+ (length prefix) 4))))
    (ok (equalp suffix (subseq frame (+ (length prefix) 4))))
    (ok (equalp #(#x30 #x0d #x0a #x0d #x0a) +chunked-terminator+))))

(deftest stream-upload-headers-content-length
  (multiple-value-bind (headers chunked-p)
      (apply-stream-upload-headers '(("accept" . "*/*")) 42)
    (ok (not chunked-p))
    (ok (equal "42" (cdr (assoc "content-length" headers :test #'string-equal))))
    (ok (null (assoc "transfer-encoding" headers :test #'string-equal)))))

(deftest stream-upload-headers-chunked
  (multiple-value-bind (headers chunked-p)
      (apply-stream-upload-headers '(("content-length" . "99")) nil)
    (ok chunked-p)
    (ok (null (assoc "content-length" headers :test #'string-equal)))
    (ok (equal "chunked"
               (cdr (assoc "transfer-encoding" headers :test #'string-equal))))))

(deftest normalize-wire-stream-vs-vector
  (let ((s (make-string-input-stream "hi")))
    (multiple-value-bind (wire headers stream-p chunked-p clen)
        (http-backend-winhttp::normalize-request-wire s nil nil)
      (declare (ignore headers))
      (ok (eq wire s))
      (ok stream-p)
      (ok chunked-p)
      (ok (null clen))))
  (let ((octets (make-array 3 :element-type '(unsigned-byte 8)
                              :initial-contents '(1 2 3))))
    (multiple-value-bind (wire headers stream-p chunked-p clen)
        (http-backend-winhttp::normalize-request-wire octets nil 3)
      (declare (ignore headers))
      (ok (equalp octets wire))
      (ok (not stream-p))
      (ok (not chunked-p))
      (ok (= 3 clen)))))

(deftest prepare-body-form-data-and-typed-data
  "http-protocol 0.2 body prep used by WinHTTP send path."
  (let ((req (make-http-request :url "http://x"
                                :form-data '(("q" . "hi there")))))
    (multiple-value-bind (wire extra clen)
        (prepare-request-body req)
      (ok (equalp (babel:string-to-octets "q=hi+there") wire))
      (ok (string-equal "application/x-www-form-urlencoded"
                        (cdr (assoc "content-type" extra :test #'string-equal))))
      (ok (= clen (length wire)))))
  (let ((req (make-http-request :url "http://x"
                                :data "hello" :data-type :text)))
    (multiple-value-bind (wire extra clen)
        (prepare-request-body req)
      (ok (equalp (babel:string-to-octets "hello") wire))
      (ok (search "text/plain"
                  (cdr (assoc "content-type" extra :test #'string-equal))
                  :test #'char-equal))
      (ok (= 5 clen)))))

(deftest response-data-with-deserializer
  (let* ((ht (make-hash-table :test #'equal))
         (_ (setf (gethash "content-type" ht) "application/json"))
         (res (make-instance 'http-response
                             :status 200
                             :headers ht
                             :body (babel:string-to-octets "{\"ok\":true}"))))
    (declare (ignore _))
    (with-data-deserializer (:json (lambda (o)
                                     (babel:octets-to-string o :encoding :utf-8)))
      (ok (search "ok" (response-data res :json) :test #'char-equal)))))

(deftest body-stream-backpressure-full-p
  (let* ((space 0)
         (s (make-winhttp-body-input-stream
             :limit 4
             :on-space (lambda () (incf space)))))
    (ok (body-feed s #(1 2 3 4)))
    (ok (body-full-p s))
    (ok (= 1 (read-byte s)))
    (ok (plusp space))
    (ok (not (body-full-p s)))))
