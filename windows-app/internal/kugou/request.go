package kugou

// SignatureType selects how transport signs outgoing KuGou requests.
type SignatureType int

const (
	SigDefault SignatureType = iota
	SigOfficialAndroid
	SigV5
	SigWeb
	SigNone
)

// Request describes an unsigned KuGou upstream API request.
type Request struct {
	Method             string
	Path               string
	Params             map[string]string
	JSONBody           interface{}
	RawBody            string
	HasRawBody         bool
	BinaryBody         []byte
	ContentType        string
	SignatureType      SignatureType
	ClearDefaultParams bool
	NotSignature       bool
	SpecificRouter     string
	SpecificDFID       string
	BaseURL            string
	CustomHeaders      map[string]string
	SessionOverrides   map[string]string
}

func NewGet(path string) *Request {
	return &Request{
		Method:        "GET",
		Path:          path,
		Params:        make(map[string]string),
		ContentType:   "application/json",
		SignatureType: SigDefault,
	}
}

func NewPost(path string) *Request {
	r := NewGet(path)
	r.Method = "POST"
	return r
}

func (r *Request) Param(k, v string) *Request {
	r.Params[k] = v
	return r
}

func (r *Request) Router(router string) *Request {
	r.SpecificRouter = router
	return r
}

func (r *Request) Base(url string) *Request {
	r.BaseURL = url
	return r
}

func (r *Request) Sig(t SignatureType) *Request {
	r.SignatureType = t
	return r
}

func (r *Request) Body(v interface{}) *Request {
	r.JSONBody = v
	r.Method = "POST"
	return r
}

func (r *Request) WithRawBody(raw string) *Request {
	r.RawBody = raw
	r.HasRawBody = true
	r.Method = "POST"
	return r
}

func (r *Request) WithBinaryBody(b []byte) *Request {
	r.BinaryBody = b
	r.Method = "POST"
	return r
}

func (r *Request) Header(k, v string) *Request {
	if r.CustomHeaders == nil {
		r.CustomHeaders = make(map[string]string)
	}
	r.CustomHeaders[k] = v
	return r
}
