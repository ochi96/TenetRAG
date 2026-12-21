export AWS_REGION=us-east-1
SCHEMA_BUCKET=$(aws ssm get-parameter \
  --region "$AWS_REGION" \
  --name /tenetrag/dev/bootstrap/buckets/db_schema_name \
  --query Parameter.Value --output text)

cd ~/home/ec2-user
mkdir -p schema
aws s3 cp "s3://${SCHEMA_BUCKET}/" schema/ --recursive --region "$AWS_REGION"
# pip install psycopg boto3
ls -la schema