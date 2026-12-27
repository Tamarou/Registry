Examples of Markdown UI, <https://markdown-ui.com/spec/>, version 0.4, 12 January 2026.
Only examples are copied here.

## 3.4 DSL

```
chart-line
id: chart_id
title: Chart Title  
height: 400
Month,Sales,Target
Jan,100,120
Feb,150,140
Mar,200,180
```

```
text-input username "Username" "Enter username" "john"
button-group env ["Development" "Staging" "Production"] "Development"
select region ["US East 1" "US West 2"] "US East 1"
select-multi services [Docker "Redis Cache" "PostgreSQL DB"] [Docker]
slider cpu 1 32 1 4

form server-config "Deploy"
  text-input name "Server Name" 
  select env ["Development" "Production"] "Development"
  slider replicas 1 10 1 3
```

```
multiple-choice-question q1 "Which planet is known as the Red Planet?" [Mars Venus Jupiter Mercury]
```

```
short-answer-question q2 "What does 'DOM' stand for?" "Type here" ["Document Object Model" DOM]
```

## 5.1 text-input

```json
{ "type": "text-input", "id": "username", "label": "Username", "placeholder": "Enter username", "default": "" }
```

```
text-input username "Username" "Enter username" ""
```

## 5.2 button-group

```json
{ "type": "button-group", "id": "env", "label": "Environment", "choices": ["Development", "Staging", "Production"], "default": "Development" }
```

```
button-group env ["Development" "Staging" "Production"] "Development"
```

## 5.3 select

```json
{ "type": "select", "id": "region", "label": "AWS Region", "choices": ["US East 1", "US West 2", "EU West 1"], "default": "US East 1" }
```

```
select region ["US East 1" "US West 2" "EU West 1"] "US East 1"
```

## 5.4 select-multi

```json
{ "type": "select-multi", "id": "services", "label": "Services", "choices": ["Redis", "PostgreSQL DB", "Nginx"], "default": ["Redis"] }
```

```
select-multi services [Redis "PostgreSQL DB" Nginx] [Redis]
```

## 5.5 slider

```json
{ "type": "slider", "id": "cpu", "label": "CPU Cores", "min": 1, "max": 32, "step": 1, "default": 4 }
```

```
slider cpu 1 32 1 4
```

## 5.6 form

```json
{
  "type": "form",
  "id": "server-config",
  "submitLabel": "Deploy",
  "fields": [
    { "type": "select", "id": "env", "choices": ["dev", "prod"] },
    { "type": "slider", "id": "replicas", "min": 1, "max": 10, "default": 3 }
  ]
}
```

## 5.7 chart-line

```json
{
  "type": "chart-line",
  "id": "sales_chart",
  "title": "Monthly Sales",
  "height": 300,
  "labels": ["Jan", "Feb", "Mar"],
  "datasets": [
    { "label": "Sales", "data": [100, 150, 200] },
    { "label": "Target", "data": [120, 140, 180] }
  ]
}
```

```
chart-line
title: Monthly Sales
height: 300
Month,Sales,Target
Jan,100,120
Feb,150,140
Mar,200,180
```

## 5.8 chart-bar

```
chart-bar
title: Quarterly Revenue
height: 400
Quarter,Revenue
Q1,125000
Q2,150000
Q3,175000
Q4,200000
```

## 5.9 chart-pie

```
chart-pie
title: Market Share
Category,Percentage
Company A,45
Company B,30
Company C,25
```

## 5.10 chart-scatter

```
chart-scatter
title: Price vs Performance
height: 350
Price,Performance,Competition
100,85,78
150,92,85
200,105,95
```

## 5.11 multiple-choice-question

```
multiple-choice-question q1 "Capital of France?" [Paris Berlin Rome Madrid] Paris true
```

## 5.12 short-answer-question

```
short-answer-question q2 "What does 'DOM' stand for?" "Type here" "Document Object Model" true
short-answer-question q3 "Name a JS framework" "Type here" [React Vue Angular Svelte] true
```

## 5.13 quiz

```
quiz js-fundamentals "JavaScript Fundamentals Quiz"
showScore: true
showProgress: true
passingScore: 70
mcq q1 "What is JavaScript?" 10 ["Programming language" "Markup language" "Database"] "Programming language"
short-answer q2 "Name a JavaScript framework" 15 "Enter framework name" [React Vue Angular Svelte]
mcq q3 "JavaScript is typed as?" 5 [Static Dynamic Both] Dynamic
short-answer q4 "What does 'DOM' stand for?" 20 "Enter your answer" ["Document Object Model" DOM]
```
