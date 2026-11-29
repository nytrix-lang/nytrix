/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[36864],b[36864],c[36864];for(long i=0;i<192;i++)for(long j=0;j<192;j++){a[i*192+j]=(i+j+seed)&15;b[i*192+j]=(i*3+j)&7;c[i*192+j]=0;}for(long i=0;i<192;i++)for(long j=0;j<192;j++)for(long k=0;k<192;k++)c[i*192+j]+=a[i*192+k]*b[j*192+k];long sum=0;for(long i=0;i<192;i++)for(long j=0;j<192;j++)sum+=(long)c[i*192+j]*(i+j+1);return sum;}
