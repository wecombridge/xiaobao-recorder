/* Standalone framing and safe generic Siren decoder, modifications (c) 2026.
 * LGPL-2.1-or-later, same terms as the FFmpeg-derived tables/category code.
 * No FFmpeg private ABI, no error concealment, no file/network access.
 */
#define FRAME_SIZE 320
#define REGION_SIZE 20
#define REGIONS 14

typedef struct {
    const uint8_t *data;
    int pos;
} Bits;

/* Never returns data beyond the physical 320-bit frame. */
static int bit(Bits *b) {
    if (b->pos >= 320) return -1;
    int v = (b->data[b->pos >> 3] >> (7 - (b->pos & 7))) & 1;
    b->pos++;
    return v;
}
static int bits(Bits *b, int n) {
    if (n < 0 || n > 16 || b->pos > 320 - n) return -1;
    int v = 0;
    while (n--) v = (v << 1) | bit(b);
    return v;
}

typedef struct {
    uint32_t dw[4];
    float stddev[64];
    _Alignas(32) float window[320];
    _Alignas(32) float prev[320];
    AVTXContext *tx;
    av_tx_fn transform;
} Decoder;

static int init_decoder(Decoder *d) {
    memset(d, 0, sizeof(*d));
    for (int i=0; i<4; i++) d->dw[i] = 1;
    for (int i=0; i<64; i++) {
        float p = powf(10, (i - 24) * 0.3010299957);
        d->stddev[i] = sqrtf(p);
    }
    for (int i=0; i<320; i++) {
        float a = ((i + 0.5f) * M_PI_2) / 320.f;
        d->window[i] = sinf(a);
    }
    const float scale = 1.0f / (22.f * 32768.f);
    return av_tx_init(&d->tx, &d->transform, AV_TX_FLOAT_MDCT, 1, 320, &scale, 0);
}
static uint32_t random_word(uint32_t dw[4]) {
    /* Unsigned modular arithmetic preserves FFmpeg's low bits without signed UB. */
    uint32_t v = dw[0] + dw[3];
    if (v & 0x8000) v++;
    dw[0]=dw[1]; dw[1]=dw[2]; dw[2]=dw[3]; dw[3]=v;
    return v;
}

static int tree_branch(int category, int node, int branch, int *next) {
    if (category<0 || category>=7 || node<0 || (branch!=0 && branch!=1) ||
        node >= decoder_tables_elements[category]-branch) return -1;
    *next=decoder_tables[category][node+branch];
    /* No valid Huffman child returns to the root (zero = unused table slot). */
    return *next ? 0 : -1;
}

static const char *decode_vectors(Bits *b, int rate, const float deviation[14],
                                  const int categories[14], float coefs[320],
                                  uint32_t dw[4], int *saturated) {
    int exhausted = 0;
    for (int r=0; r<REGIONS; r++) {
        int cat = categories[r];
        if (cat < 0 || cat > 7) return "categories";
        if (exhausted) cat = 7;
        float *out = coefs + r*20;
        if (cat < 7) {
            for (int v=0; v<number_of_vectors[cat]; v++) {
                int node=0;
                do {
                    if (b->pos==320) { exhausted=1; break; }
                    int branch=bit(b);
                    if (tree_branch(cat,node,branch,&node)<0) return "tree";
                } while (!(node&1));
                if (exhausted) break;
                unsigned index=(unsigned)node>>1;
                float values[5];
                int signs=0;
                for (int j=0; j<vector_dimension[cat]; j++) {
                    unsigned q=index & ((1u<<index_table[cat])-1);
                    index >>= index_table[cat];
                    if (q >= FF_ARRAY_ELEMS(mlt_quant[cat])) return "tree";
                    values[j]=mlt_quant[cat][q];
                    signs += values[j] != 0;
                }
                if (index) return "tree";
                /* All signs belong to one vector. A partial sign group is logical
                 * exhaustion, including its unread bits: not normal padding. */
                if (320-b->pos < signs) { exhausted=1; break; }
                for (int j=0; j<vector_dimension[cat]; j++) {
                    float value=values[j];
                    if (value) value *= bit(b) ? deviation[r] : -deviation[r];
                    *out++=value*22;
                }
            }
            if (exhausted) {
                if (rate != 15) return "bits";
                *saturated=1;
                cat=7; /* Replace this ENTIRE region, including decoded vectors. */
            }
        }
        if (cat >= 5) {
            float noise;
            int nonzero=0;
            out=coefs+r*20;
            if (cat==7) noise=deviation[r]*0.70711f;
            else {
                for (int j=0; j<20; j++) {
                    if (out[j]!=0) {
                        nonzero++;
                        if (cat==5 && fabsf(out[j])>44*deviation[r]) nonzero+=3;
                    }
                }
                if (nonzero>19) nonzero=19;
                noise=deviation[r]*(cat==5 ? noise_category5[nonzero] : noise_category6[nonzero]);
            }
            /* Noise and quantized coefficients share the same MLT scale. */
            noise*=22;
            uint32_t a=random_word(dw), c=random_word(dw);
            for (int j=0; j<10; j++) {
                if (cat==7 || out[j]==0) {out[j]=(a&1) ? noise : -noise; a>>=1;}
                if (cat==7 || out[j+10]==0) {out[j+10]=(c&1) ? noise : -noise; c>>=1;}
            }
        }
    }
    /* Logical bitsLeft=-1 when exhausted: residual partial signs aren't padding. */
    if (!exhausted) while (b->pos < 320) if (!bit(b)) return "padding";
    return NULL;
}

/* Returns a fixed reason or NULL. Invalid frames never commit RNG/overlap state. */
static const char *decode_frame(Decoder *d, const uint8_t frame[40],
                                uint8_t pcm[640], int *saturated) {
    Bits b = {frame, 0};
    int power[REGIONS], categories[REGIONS], balance[16];
    float deviation[REGIONS];
    _Alignas(32) float coefs[320] = {0};
    _Alignas(32) float transformed[320];
    uint32_t dw[4];
    memcpy(dw, d->dw, sizeof(dw));
    *saturated = 0;
    power[0] = bits(&b, 5) - 7;
    deviation[0] = d->stddev[power[0] + 24];
    for (int r=1; r<REGIONS; r++) {
        int node = 0;
        do {
            if (320-b.pos < 4+REGIONS-r) return "envelope";
            if (node < 0 || node >= 24) return "tree";
            node = differential_decoder_tree[r-1][node][bit(&b)];
        } while (node > 0);
        int raw_power = power[r-1] - node - 12;
        /* Validate the un-clipped envelope, never hide out-of-range powers. */
        if (raw_power < -15 || raw_power > 24) return "envelope";
        power[r] = raw_power;
        deviation[r] = d->stddev[power[r] + 24];
    }
    int rate = bits(&b, 4);
    if (rate < 0) return "bits";
    if (categorize_regions(REGIONS, 320-b.pos, power, categories, balance) < 0)
        return "categories";
    for (int i=0; i<rate; i++) {
        if (balance[i]<0 || balance[i]>=REGIONS) return "categories";
        categories[balance[i]]++;
    }
    const char *why=decode_vectors(&b,rate,deviation,categories,coefs,dw,saturated);
    if (why) return why;
    /* Map public inverse-MDCT coordinates to orthonormal DCT-IV. The legacy
     * generic Siren path used DST-IV coordinates and a different overlap order.
     * This identity was checked against all 320 basis vectors and an independent
     * mathematical DCT, not against the legacy decoder's PCM as golden. */
    _Alignas(32) float reversed[320];
    for (int k=0; k<320; k++) reversed[k]=coefs[319-k]*((k&1)?1:-1);
    d->transform(d->tx, transformed, reversed, sizeof(float));
    const float normalization=(float)(22*sqrt(2.0/320));
    for (int n=0; n<320; n++) transformed[n]*=normalization*((n&1)?1:-1);
    float samples[320];
    for (int i=0; i<160; i++) {
        samples[i]=d->window[i]*transformed[159-i]+d->window[319-i]*d->prev[160+i];
        samples[160+i]=d->window[160+i]*transformed[i]-d->window[159-i]*d->prev[319-i];
    }
    for (int i=0; i<320; i++) {
        float scaled=samples[i]*32768.f;
        if (!isfinite(scaled)) return "numeric";
        long n;
#if defined(__aarch64__)
        /* swresample NEON: FCVTZS #31 then SQRSHRN #16 (ties toward +inf).
         * Do not use lrintf: two public-fixture samples land on exact .5 ties. */
        double fixed = (double)samples[i] * 2147483648.0;
        int64_t q = fixed >= 2147483647.0 ? INT32_MAX :
                    fixed <= -2147483648.0 ? INT32_MIN : (int64_t)fixed;
        n = (long)floor((double)(q + 32768) / 65536.0);
        if (n > 32767) n = 32767;
#else
        n = scaled >= 32767.f ? 32767 : scaled <= -32768.f ? -32768 : lrintf(scaled);
#endif
        uint16_t u=(uint16_t)n;
        pcm[2*i]=(uint8_t)u; pcm[2*i+1]=(uint8_t)(u>>8);
    }
    memcpy(d->prev, transformed, sizeof(d->prev));
    memcpy(d->dw, dw, sizeof(dw));
    return NULL;
}

/* Exact reads are bounded and accept fragmented pipes; EOF only between frames. */
static int read_exact(uint8_t *out, size_t n) {
    size_t have=0;
    while (have<n) {
        ssize_t got=read(STDIN_FILENO,out+have,n-have);
        if (got<0) { if (errno==EINTR) continue; return -1; }
        if (!got) return have ? -2 : 0;
        have+=(size_t)got;
    }
    return 1;
}
static int write_exact(int fd, const void *data, size_t len) {
    const uint8_t *p=data;
    while (len) {
        ssize_t n=write(fd,p,len);
        if (n<0) { if (errno==EINTR) continue; return -1; }
        if (!n) return -1;
        p+=n; len-=(size_t)n;
    }
    return 0;
}
static int log_line(const char *line) {
    /* Each diagnostic fits PIPE_BUF and is a single successful write. */
    size_t len=strlen(line);
    ssize_t n;
    do n=write(STDERR_FILENO,line,len); while(n<0 && errno==EINTR);
    return n==(ssize_t)len ? 0 : -1;
}
static int fatal(const char *reason) {
    char line[96]; snprintf(line,sizeof(line),"SIREN_FATAL reason=%s\n",reason);
    log_line(line); return 1;
}
static uint32_t adler(const uint8_t pcm[640]) {
    uint32_t a=0,b=0;
    for (int i=0; i<640; i++) { a=(a+pcm[i])%65521; b=(b+a)%65521; }
    return (b<<16)|a;
}
int main(int argc, char **argv) {
    signal(SIGPIPE,SIG_IGN);
    if (log_line("#software: B01ASirenDecoder 1\n#tb 0: 1/16000\n#media_type 0: audio\n#codec_id 0: pcm_s16le\n#sample_rate 0: 16000\n#channel_layout_name 0: mono\n")) return 1;
    if (argc!=2 || strcmp(argv[1],"--stream")) return fatal("argv");
    uint8_t header[10];
    if (read_exact(header,10)!=1 || memcmp(header,"B01ASIRN1\n",10)) return fatal("header");
    Decoder d;
    if (init_decoder(&d)<0) return fatal("init");
    int result=0;
    for (uint64_t frame_index=0;;frame_index++) {
        uint8_t frame[40],pcm[640];
        int r=read_exact(frame,40);
        if (!r) break;
        if (r<0) { result=fatal(r==-2?"partial_frame":"read"); break; }
        if (frame_index > (uint64_t)INT64_MAX/320) { result=fatal("overflow"); break; }
        int saturated;
        const char *reason=decode_frame(&d,frame,pcm,&saturated);
        char line[160];
        if (reason) {
            snprintf(line,sizeof(line),"SIREN_INVALID_FRAME frame=%" PRIu64 " reason=%s\n",frame_index,reason);
            if (log_line(line)) { result=1; break; }
            continue;
        }
        if (saturated) {
            snprintf(line,sizeof(line),"SIREN_VALID_SATURATION frame=%" PRIu64 "\n",frame_index);
            if (log_line(line)) { result=1; break; }
        }
        if (write_exact(STDOUT_FILENO,pcm,sizeof(pcm))) { result=fatal("write"); break; }
        uint64_t pts=frame_index*320;
        snprintf(line,sizeof(line),"0, %" PRIu64 ", %" PRIu64 ", 320, 640, 0x%08" PRIx32 "\n",pts,pts,adler(pcm));
        if (log_line(line)) { result=1; break; }
    }
    av_tx_uninit(&d.tx);
    return result;
}
